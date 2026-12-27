import XCTest

/// Phase 4b: T3a select several, T3b move to folder, N14 Recently Deleted (iPad).
@MainActor
final class SelectMoveUITests: XCTestCase {
    func testSelectTwoMoveThenDeleteAndRestore() {
        useLandscape()
        let app = launch()
        tapHome(app)
        let welcome = app.buttons["notebookTile_Welcome to Margin"]
        let lecture = app.buttons["notebookTile_Lecture Notes"]
        XCTAssertTrue(lecture.appears(timeout: 8))

        // T3a: select both documents.
        XCTAssertFalse(app.buttons["selectButton"].isSelected, "not selecting yet")
        app.buttons["selectButton"].tap()
        welcome.tap()
        lecture.tap()
        XCTAssertTrue(waitFor { welcome.isSelected && lecture.isSelected })
        XCTAssertEqual(app.staticTexts["selectionCount"].label, "2 selected")
        shot("w3-l6-t3a-selection", app)

        // T3b: move them into Projects.
        app.buttons["actionBar_move"].tap()
        let projects = app.buttons["moveFolder_Projects"]
        projects.waitAndTap()
        shot("w3-l6-t3b-move", app)
        app.button(where: "label == 'Move' AND identifier != 'actionBar_move'").tap()
        XCTAssertTrue(waitFor { !projects.exists })
        XCTAssertFalse(app.buttons["actionBar_move"].exists, "selection ends after the move")

        app.buttons["sidebarFolder_Projects"].tap()
        XCTAssertTrue(welcome.appears(timeout: 5))
        XCTAssertTrue(lecture.exists)
        shot("w3-l6-r3-folder", app)

        // Delete both from the folder.
        app.buttons["selectButton"].tap()
        app.buttons["selectAllButton"].tap()
        XCTAssertTrue(waitFor { welcome.isSelected && lecture.isSelected })
        app.buttons["actionBar_delete"].tap()
        XCTAssertTrue(waitFor { !welcome.exists && !lecture.exists })
        shot("deleted with undo", app)
        app.buttons["undoDeleteButton"].tap()
        XCTAssertTrue(waitFor { welcome.exists && lecture.exists }, "back in the folder they were in")
        app.buttons["selectButton"].tap()
        app.buttons["selectAllButton"].tap()
        app.buttons["actionBar_delete"].tap()
        XCTAssertTrue(waitFor { !welcome.exists && !lecture.exists })
        shot("w3-l6-n15a-empty-folder", app)

        // N14: restore one with its Restore button, the other through selection.
        app.buttons["sidebarTrash"].tap()
        let restoreWelcome = app.buttons["restoreButton_Welcome to Margin"]
        XCTAssertTrue(restoreWelcome.appears(timeout: 5))
        XCTAssertFalse(app.buttons["deleteNowButton_Lecture Notes"].exists)
        XCTAssertFalse(app.buttons["emptyTrashButton"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '30 days left'")).firstMatch.exists
                      || app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '30 days left'")).firstMatch.exists)
        shot("w3-l6-n14-recently-deleted", app)
        restoreWelcome.tap()
        XCTAssertTrue(waitFor { !restoreWelcome.exists })
        app.buttons["selectButton"].tap()
        app.buttons["notebookTile_Lecture Notes"].tap()
        app.buttons["actionBar_restore"].tap()
        XCTAssertTrue(app.staticTexts["Nothing deleted"].appears(timeout: 5))

        // Both are back in Projects.
        app.buttons["sidebarFolder_Projects"].tap()
        XCTAssertTrue(welcome.appears(timeout: 5))
        XCTAssertTrue(lecture.exists)
    }

    private func launch() -> XCUIApplication {
        launchApp(Seed.folders + ["-MarginSelectMoveTest", "YES"])
    }
}
