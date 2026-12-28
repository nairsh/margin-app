import XCTest

/// Automatic backup (Settings > Backup; "Sync & backup" once there is sync): choosing a folder makes the first backup at once, and Restore from Backup
/// finds it. `-MarginBackupTestFolder` stands in for the Files picker. Data: `Seed.folders`.
@MainActor
final class BackupUITests: XCTestCase {
    func testChoosingAFolderBacksUpAndRestoreFindsIt() {
        let app = launchApp(Seed.folders + ["-MarginBackupTestFolder", "YES"])
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Welcome to Margin"].appears(timeout: 8))
        openSettings(app, section: "sync")
        let last = app.descendants(matching: .any)["backupLast"].firstMatch
        XCTAssertTrue(last.appears(timeout: 5))
        XCTAssertEqual(last.value as? String, "Never")
        XCTAssertTrue(app.buttons["backUpNow"].isEnabled, "it asks for a folder first")
        XCTAssertFalse(app.buttons["backupKeep"].isEnabled)
        app.buttons["backupLocation"].tap()
        let made = wait("value BEGINSWITH 'Today'", last, timeout: 20)
        shot("Automatic backup after choosing", app)
        let problem = app.descendants(matching: .any)["backupProblem"].firstMatch
        XCTAssertTrue(made, "Last backup says \(last.value ?? "nothing"); \(problem.exists ? problem.label : "no problem shown")")
        XCTAssertEqual(app.switches["backupToggle"].value as? String, "1")
        XCTAssertFalse(app.descendants(matching: .any)["backupProblem"].exists)
        XCTAssertTrue(app.buttons["backUpNow"].isEnabled)
        shot("Automatic backup settings", app)
        app.buttons["settingsRestoreBackup"].tap()
        XCTAssertTrue(app.buttons["restoreConfirm"].appears(timeout: 5))
        XCTAssertTrue(wait("isEnabled == true", app.buttons["restoreConfirm"], timeout: 10), "the backup is listed and chosen")
        XCTAssertTrue(app.staticTexts["Picked Backups"].exists)
        shot("Restore from the automatic backup", app)
        app.buttons["restoreConfirm"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["restoreResult"].firstMatch.appears(timeout: 20))
    }

    /// One backup before an exam or an update, without turning the daily ones on.
    func testBackUpNowAsksForAFolderAndLeavesAutomaticBackupOff() {
        let app = launchApp(Seed.folders + ["-MarginBackupTestFolder", "YES"])
        tapHome(app)
        openSettings(app, section: "sync")
        let last = app.descendants(matching: .any)["backupLast"].firstMatch
        XCTAssertTrue(last.appears(timeout: 5))
        shot("Backup without a folder", app)
        app.buttons["backUpNow"].tap()
        XCTAssertTrue(wait("value BEGINSWITH 'Today'", last, timeout: 20), "Last backup says \(last.value ?? "nothing")")
        XCTAssertEqual(app.switches["backupToggle"].value as? String, "0")
        XCTAssertTrue(app.buttons["backupKeep"].isEnabled)
    }
}
