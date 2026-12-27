import XCTest

/// Package P8d: the V3.5 tag editor (T1, Figma 137:65577). A document's Tags… command opens the editor; tags are
/// added, created with a colour, renamed, merged, recoloured, deleted (with the count of documents and a
/// confirmation) and taken off a document; the sidebar's Tags section opens the same editor on the library's tags.
@MainActor
final class TagEditorUITests: XCTestCase {
    /// The editor for the open document, from the title menu's Tags… command.
    private func openEditorFromDocument(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["documentTitleMenu"].tap()
        app.buttons["Tags…"].waitAndTap()
        let sheet = app.element("tagEditorSheet")
        XCTAssertTrue(sheet.appears(timeout: 5))
        return sheet
    }

    /// Makes sure the sidebar is showing: a document folds it away on a crowded window.
    private func openEditorFromSidebarMenu(_ app: XCUIApplication) {
        let edit = app.buttons["editTagsButton"]
        guard !edit.appears(timeout: 2) else { return }
        app.buttons["toggleSidebarButton"].tap()
        XCTAssertTrue(edit.appears(timeout: 5), "the sidebar has a Tags section")
        waitStill(edit)   // a tap while the sidebar slides in lands beside the button
    }

    func testDoneCommitsWithoutReturn() {
        let app = launchApp(Seed.demoNoPages)
        openEditorFromDocument(app)
        app.buttons["tagNewButton"].tap()
        let field = app.textFields["tagNameField"]
        XCTAssertTrue(field.appears(timeout: 5))
        field.typeText("Botany")
        app.buttons["tagEditorDone"].tap()
        openEditorFromSidebarMenu(app)
        XCTAssertTrue(app.buttons["sidebarTag_Botany"].appears(timeout: 5))
    }

    /// Document editor: create a tag with a colour, see it on the document and in the sidebar, rename it (stays the
    /// same tag), recolour it, then delete it with the document count and the confirmation. Screenshots at each step.
    func testDocumentTagEditorCreateRenameRecolourDelete() {
        let app = launchApp(Seed.demoNoPages)
        openEditorFromDocument(app)
        shot("8d empty document tags", app)

        // New tag → "Biology" in green. The name field takes the keyboard at once (no tap); Return commits the name.
        app.buttons["tagNewButton"].tap()
        let field = app.textFields["tagNameField"]
        XCTAssertTrue(field.appears(timeout: 5))
        XCTAssertEqual(field.value as? String, "Tag name", "New tag starts with an empty name field (its placeholder)")
        field.typeText("Biology\n")
        XCTAssertTrue(app.buttons["tagRow_Biology"].appears(timeout: 5), "the new tag is in the document's list")
        app.buttons["tagColor_green"].tap()
        XCTAssertTrue(wait("isSelected == true", app.buttons["tagColor_green"]))
        shot("8d new tag in green", app)
        app.buttons["tagEditorDone"].tap()
        XCTAssertTrue(wait("exists == false", app.element("tagEditorSheet")), "Done closes the editor")
        openEditorFromSidebarMenu(app)
        XCTAssertTrue(app.buttons["sidebarTag_Biology"].appears(timeout: 5), "the sidebar shows the new tag")

        // Reopen a document's editor: it lists its tag, selected, with the colour that was picked.
        app.buttons["documentTitleMenu"].tap()
        app.buttons["Tags…"].waitAndTap()
        XCTAssertTrue(app.element("tagEditorSheet").appears(timeout: 5))
        let row = app.buttons["tagRow_Biology"]
        XCTAssertTrue(row.appears(timeout: 5))
        if !row.isSelected {
            row.tap()
            XCTAssertTrue(wait("isSelected == true", row), "tapping the row edits that tag")
        }
        XCTAssertTrue(app.buttons["tagColor_green"].isSelected, "the row shows the colour picked when it was made")

        row.tap()
        XCTAssertTrue(wait("value == 'Off document'", row))
        app.buttons["tagEditorDone"].tap()
        XCTAssertTrue(wait("exists == false", app.element("tagEditorSheet")))
        _ = openEditorFromDocument(app)
        XCTAssertTrue(wait("value == 'Off document'", row), "Removing a tag preserves it in the library")
        if !row.isSelected { row.tap() }
        row.tap()
        XCTAssertTrue(wait("value == 'On document'", row))

        // Rename in place (spaces trimmed): the same tag stays on the document.
        let nameField = app.textFields["tagNameField"]
        XCTAssertTrue(wait("value == 'Biology'", nameField))
        nameField.enter("  Cell Biology \n", clearing: 7)
        XCTAssertTrue(app.buttons["tagRow_Cell Biology"].appears(timeout: 5), "renamed in the list")
        app.buttons["tagColor_red"].tap()
        XCTAssertTrue(wait("isSelected == true", app.buttons["tagColor_red"]), "recoloured red")
        app.buttons["tagEditorDone"].tap()
        XCTAssertTrue(wait("exists == false", app.element("tagEditorSheet")), "Done closes the editor")
        if !app.buttons["sidebarTag_Cell Biology"].appears(timeout: 2) { app.buttons["toggleSidebarButton"].tap() }
        XCTAssertTrue(app.buttons["sidebarTag_Cell Biology"].appears(timeout: 5), "the sidebar shows the new name")
        XCTAssertFalse(app.buttons["sidebarTag_Biology"].exists)

        // Delete: the confirmation names the tag and the documents it is on; Cancel keeps it.
        openEditorFromDocument(app)
        let cellRow = app.buttons["tagRow_Cell Biology"]
        XCTAssertTrue(cellRow.appears(timeout: 5))
        if !cellRow.isSelected { cellRow.tap() }
        XCTAssertTrue(wait("isSelected == true", cellRow))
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
        XCTAssertTrue(wait("exists == true", app.buttons["tagNewButton"]))
        app.buttons["tagEditorDone"].tap()
        XCTAssertTrue(wait("exists == false", app.element("tagEditorSheet")))
        XCTAssertFalse(app.buttons["sidebarTag_Cell Biology"].exists, "the tag is gone everywhere")
    }

    /// Sidebar editor: the Tags section's command opens the library's editor; an existing tag is added to / taken
    /// off a document by tapping its row, a new tag is created with a colour, renamed, and deleted with the count
    /// of documents in its confirmation.
    func testSidebarTagEditorAddCreateRenameDelete() {
        let app = launchApp(Seed.demoNoPages)
        // One tag first, through the document's editor, so the sidebar's Tags section exists.
        openEditorFromDocument(app)
        app.buttons["tagNewButton"].tap()
        let first = app.textFields["tagNameField"]
        XCTAssertTrue(first.appears(timeout: 5))
        first.typeText("Exam\n")
        XCTAssertTrue(app.buttons["tagRow_Exam"].appears(timeout: 5))
        app.buttons["tagColor_red"].tap()
        app.buttons["tagEditorDone"].tap()
        XCTAssertTrue(wait("exists == false", app.element("tagEditorSheet")))

        openEditorFromSidebarMenu(app)
        app.buttons["editTagsButton"].waitAndTap("the sidebar's Tags section opens the editor")
        XCTAssertTrue(app.element("tagEditorSheet").appears(timeout: 5))
        let exam = app.buttons["tagRow_Exam"]
        XCTAssertTrue(exam.appears(timeout: 5))
        // The New tag column opens first. Tapping the row selects Exam for editing; the row counts the document it
        // is on. Tapping the selected row toggles it on the document: off, then on again.
        XCTAssertTrue(wait("label CONTAINS '1 document'", exam), "the row counts the document it is on: \(exam.label)")
        if !exam.isSelected { exam.tap() }
        XCTAssertTrue(wait("isSelected == true", exam))
        exam.tap()
        XCTAssertTrue(wait("label CONTAINS '0 documents'", exam), "tapping it takes the tag off the document: \(exam.label)")
        exam.tap()
        XCTAssertTrue(wait("label CONTAINS '1 document'", exam), "tapping it again puts it back on the document: \(exam.label)")

        // New tag "Lecture" in blue: the row is created, selected, and put on the document.
        app.buttons["tagNewButton"].tap()
        let nameField = app.textFields["tagNameField"]
        XCTAssertTrue(nameField.appears(timeout: 5))
        nameField.typeText("Lecture\n")
        let lecture = app.buttons["tagRow_Lecture"]
        XCTAssertTrue(lecture.appears(timeout: 5))
        XCTAssertTrue(wait("label CONTAINS '1 document'", lecture), "the new tag is on the document: \(lecture.label)")
        app.buttons["tagColor_blue"].tap()
        XCTAssertTrue(wait("isSelected == true", app.buttons["tagColor_blue"]))
        shot("8d sidebar editor with tags", app)

        // Rename "Lecture" to "Lectures": the row follows.
        let rename = app.textFields["tagNameField"]
        rename.enter("Lectures\n", clearing: 7)
        XCTAssertTrue(app.buttons["tagRow_Lectures"].appears(timeout: 5))
        XCTAssertFalse(app.buttons["tagRow_Lecture"].exists)
        app.buttons["tagEditorDone"].tap()
        XCTAssertTrue(wait("exists == false", app.element("tagEditorSheet")))
        XCTAssertTrue(app.buttons["sidebarTag_Lectures"].appears(timeout: 5), "the sidebar shows the renamed tag")
        XCTAssertTrue(app.buttons["sidebarTag_Exam"].exists)

        // Delete "Lectures": it was on one document, which the confirmation says.
        openEditorFromSidebarMenu(app)
        app.buttons["editTagsButton"].tap()
        app.buttons["tagRow_Lectures"].waitAndTap()
        app.buttons["tagDeleteButton"].tap()
        let question = app.staticTexts["tagDeleteQuestion"]
        XCTAssertTrue(question.appears(timeout: 5))
        XCTAssertTrue(question.label.contains("1 document"), question.label)
        app.buttons["tagDeleteConfirm"].tap()
        XCTAssertTrue(wait("exists == false", app.buttons["tagRow_Lectures"]))
        XCTAssertTrue(app.buttons["tagRow_Exam"].appears(timeout: 5), "the other tag stays")
        app.buttons["tagEditorDone"].tap()
        XCTAssertFalse(app.buttons["sidebarTag_Lectures"].exists)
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
        // The document editor lists only assigned tags. Entering an existing name links it.
        app.buttons["tagNewButton"].waitAndTap()
        let field = app.textFields["tagNameField"]
        XCTAssertTrue(field.appears(timeout: 5))
        field.typeText("Biology\n")
        let row = app.buttons["tagRow_Biology"]
        XCTAssertTrue(row.appears(timeout: 5))
        XCTAssertTrue(wait("isSelected == true", row))
        shot("Notebook tag selection", app)
        app.buttons["tagEditorDone"].tap()
        showSidebar(app)
        app.buttons["sidebarTag_Biology"].tap()
        XCTAssertTrue(app.buttons["matchedNotebook_Welcome to Margin"].appears(timeout: 8))
        XCTAssertTrue(app.buttons["matchedPage_1"].exists)
        shot("Tag contains notebook and page", app)
        app.buttons["matchedPage_1"].tap()
        XCTAssertTrue(app.staticTexts["currentPageLabel"].appears(timeout: 5))
    }
}
