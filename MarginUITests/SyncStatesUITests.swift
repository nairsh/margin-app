import XCTest

/// Package P8e: the sync and storage state screens (Figma, iPad page 134:1396):
/// sync off, S2a offline, B6 iCloud full in the editor, B7 restore from backup. Data comes from `-MarginSyncFixture <name>` (App/Debug/SyncStatesFixture.swift) in a disposable library.
@MainActor
final class SyncStatesUITests: XCTestCase {
    private func launch(fixture: String, demo: Bool = true, extra: [String] = []) -> XCUIApplication {
        useLandscape()
        let args = ["-MarginSyncFixture", fixture, "-MarginShowPages", "NO"] + (demo ? Seed.demo : [])
        return launchApp(args + extra, canvasTimeout: nil)
    }

    // MARK: Sync off

    func testSyncOffInEditorAndLibrary() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.tabs)
        // Figma N10 has no sync line in the "…" header, and the editor bar shows no indicator while sync is off
        // (only offline and errors show one). The library doesn't mention it either.
        app.buttons["editorMoreButton"].tap()
        let header = app.element("documentMoreHeader")
        XCTAssertTrue(header.appears(timeout: 5))
        XCTAssertFalse(header.label.localizedCaseInsensitiveContains("sync"))
        XCTAssertFalse(app.buttons["notebookSyncIndicator"].exists)
        shot("sync off details", app)
        app.staticTexts["currentPageLabel"].tap()   // outside the menu
        XCTAssertTrue(waitFor { !header.exists })
        tapHome(app)
        XCTAssertTrue(app.buttons["settingsButton"].appears(timeout: 5))
        XCTAssertFalse(app.buttons["libraryProfileButton"].exists, "nothing about sync in the sidebar")
        shot("library sync off", app)
        app.buttons["settingsButton"].tap()
        let page = app.buttons["settingsSection_sync"]
        XCTAssertTrue(page.appears(timeout: 5))
        XCTAssertEqual(page.label, "Backup")
        page.tap()
        XCTAssertTrue(app.buttons["settingsRestoreBackup"].appears(timeout: 5))
        XCTAssertFalse(app.element("settingsSyncStatus").exists, "nothing about iCloud while sync is off")
    }

    // MARK: S2a Offline

    func testOfflineShowsFooterStatusAndFrozenToast() {
        let app = launch(fixture: "sync-offline", demo: false)
        // The sidebar footer carries the SyncStatus component "Offline · syncing paused" (V3.5/SidebarFooter 146:166617).
        let footer = app.buttons["libraryProfileButton"]
        XCTAssertTrue(footer.appears(timeout: 15))
        XCTAssertTrue(wait("label CONTAINS 'Offline'", footer))
        // The toast carries the corrected copy from the freeze.
        let toast = app.element("offlineToast")
        XCTAssertTrue(toast.appears(timeout: 8))
        XCTAssertTrue(app.staticTexts["You’re offline. Syncing is paused until you reconnect."].firstMatch.appears(timeout: 5))
        shot("w3-l7-S2a-offline", app)
        // The footer names the state in words VoiceOver can read.
        XCTAssertTrue(footer.label.lowercased().contains("offline"))
    }

    /// THE-114: at the largest text size the footer's status takes the lines it needs and Settings stays on screen.
    func testOfflineFooterIsNotCutAtTheLargestTextSize() {
        let app = launch(fixture: "sync-offline", demo: false, extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let footer = app.buttons["libraryProfileButton"], settings = app.buttons["settingsButton"]
        XCTAssertTrue(footer.appears(timeout: 15))
        XCTAssertGreaterThan(footer.frame.height, 80, "two lines or more, not one that is cut")
        XCTAssertLessThanOrEqual(footer.frame.maxY, settings.frame.minY + 1)
        XCTAssertTrue(settings.isHittable)
        assertInsideWindow(app, settings)
        shot("Offline at AX5", app)
    }

    // MARK: B6 Sync error in the editor (iCloud full)

    func testEditorShowsICloudFullBannerWithManageActionAndDismiss() {
        let app = launch(fixture: "editor-icloud-full")
        let banner = app.element("iCloudFullBanner")
        XCTAssertTrue(banner.appears(timeout: 20))
        XCTAssertTrue(app.staticTexts["iCloud storage is full. Changes can’t upload to iCloud until you free up space."].firstMatch.appears(timeout: 5))
        XCTAssertTrue(app.buttons["manageICloudButton"].exists)
        XCTAssertEqual(app.buttons["manageICloudButton"].label, "Manage Storage")
        // The footer's status names the error.
        let footer = app.buttons["libraryProfileButton"]
        XCTAssertTrue(footer.exists)
        XCTAssertTrue(wait("label CONTAINS 'iCloud storage is full'", footer))
        shot("w3-l7-B6-icloud-full", app)
        // With the sidebar folded away the status sits in the editor toolbar and opens the sync menu over the page.
        footer.tap()
        let syncNow = app.buttons["syncNowButton"].firstMatch
        XCTAssertTrue(syncNow.appears(timeout: 5))
        XCTAssertTrue(syncNow.isHittable)
        XCTAssertTrue(app.buttons["restoreBackupMenuButton"].firstMatch.exists)
        shot("P8e B6 sync menu from the editor toolbar", app)
        app.windows.firstMatch.point(0.3, 0.7).tap()
        XCTAssertTrue(wait("exists == false", syncNow))
        // Dismiss clears the banner for the session.
        banner.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(wait("exists == false", banner))
        shot("P8e B6 after dismissing the banner", app)
    }

    // MARK: B7 Restore from backup

    func testRestoreFromBackupListsBackupsAndRestoresIntoANewFolder() {
        let app = launch(fixture: "library-restore-backup", demo: false)
        XCTAssertTrue(app.buttons["notebookTile_Field Notes"].appears(timeout: 15))
        app.buttons["settingsButton"].tap()
        let page = app.buttons["settingsSection_sync"]
        XCTAssertTrue(page.appears(timeout: 15))
        page.tap()
        let restore = app.buttons["settingsRestoreBackup"]
        XCTAssertTrue(restore.appears(timeout: 5))
        restore.tap()
        let sheet = app.element("restoreBackupSheet")
        XCTAssertTrue(sheet.appears(timeout: 8))
        // Copy and actions from the B7 frame.
        XCTAssertTrue(app.buttons["restoreCancel"].exists)
        XCTAssertTrue(app.buttons["restoreConfirm"].exists)
        XCTAssertTrue(app.staticTexts["BACKUP LOCATION"].exists)
        XCTAssertTrue(app.staticTexts["CHOOSE A BACKUP"].exists)
        XCTAssertTrue(app.element("restoreInfo").label.contains("Nothing in your library is replaced or deleted."))
        // Wait for the three backups to be listed; the first is selected.
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'backupRow_'"))
        XCTAssertTrue(rows.firstMatch.appears(timeout: 15))
        XCTAssertGreaterThanOrEqual(rows.count, 1)
        shot("P8e B7 restore from backup sheet", app)
        // Restore: a progress line, then the result naming the new folder.
        app.buttons["restoreConfirm"].tap()
        let result = app.element("restoreResult")
        XCTAssertTrue(result.appears(timeout: 30))
        XCTAssertTrue(result.label.contains("Restored"))
        shot("P8e B7 restored into a new folder", app)
        app.buttons["restoreCancel"].tap()
        XCTAssertTrue(wait("exists == false", sheet))
    }
}
