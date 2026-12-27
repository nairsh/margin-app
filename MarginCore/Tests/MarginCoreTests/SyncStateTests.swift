import Foundation
import Testing
@testable import MarginCore

// Package P8e: sync and storage state copy (frozen V3.5 strings) and the B7 rules.

// MARK: - Frozen copy

@Test func frozenOfflineCopy() {
    // S2a: footer status and the corrected toast copy (coverage report row S2a).
    #expect(SyncCopyTable.offline == "Offline · syncing paused")
    #expect(SyncCopyTable.offlineToast == "You’re offline. Syncing is paused until you reconnect.")
    #expect(SyncCopyTable.offlineBanner == SyncCopyTable.offlineToast)
}

@Test func frozenStorageAndICloudCopy() {
    // B6: the iCloud-full banner matches V3.5/Banner.
    #expect(SyncCopyTable.bannerICloudFull == "iCloud storage is full. Changes can’t upload to iCloud until you free up space.")
    #expect(SyncCopyTable.bannerManageICloud == "Manage Storage")
    #expect(SyncCopyTable.bannerDeviceStorageFull("iPad") == "iPad storage is full. Free up space to keep editing.")
    #expect(SyncCopyTable.bannerManageStorage == "Manage Storage")
    #expect(SyncCopyTable.bannerPagesDeleted == "Pages with changes were deleted on another device.")
    #expect(SyncCopyTable.bannerReviewRestore == "Review & Restore")
    #expect(SyncCopyTable.synced == "Synced")
    #expect(SyncCopyTable.syncing == "Syncing…")
    #expect(SyncCopyTable.iCloudFull == "iCloud is full")
    #expect(SyncCopyTable.syncProblem == "Sync problem")
    #expect(SyncCopyTable.syncedMessage == "Synced with iCloud")
    #expect(SyncCopyTable.syncingMessage == "Syncing changes…")
    #expect(SyncCopyTable.offlineMessage == "Offline: changes are saved on this device")
    #expect(SyncCopyTable.quotaMessage == "Sync error: iCloud storage is full")
    #expect(SyncCopyTable.accountChangedMessage == "Sync paused: a different iCloud account signed in")
    #expect(SyncCopyTable.offMessage == "Sync off: iCloud not set up")
    #expect(SyncCopyTable.otherMessage("boom") == "Sync error: boom")
    #expect(SyncCopyTable.syncPopoverLocalFirst == "Your notes are always saved on this device first.")
}

@Test func frozenRestoreFromBackupCopy() {
    #expect(SyncCopyTable.restoreTitle == "Restore from Backup")
    #expect(SyncCopyTable.restoreConfirm == "Restore")
    #expect(SyncCopyTable.restoreBackupLocation == "BACKUP LOCATION")
    #expect(SyncCopyTable.restoreChooseBackup == "CHOOSE A BACKUP")
    #expect(SyncCopyTable.restoreInfo(folder: "17 Dec 2026") == "Restores into a new folder “Restored 17 Dec 2026”. Nothing in your library is replaced or deleted. When it finishes, a report lists anything that couldn’t be restored.")
    // Sizes follow the device's number format ("1,8 GB" in German), so expect the system formatter's text.
    let size = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    #expect(SyncCopyTable.backupMeta(documents: 214, folders: 18, bytes: 1_800_000_000) == "214 documents · 18 folders · \(size(1_800_000_000))")
    #expect(SyncCopyTable.backupMeta(documents: 1, folders: 1, bytes: 1_000_000) == "1 document · 1 folder · \(size(1_000_000))")
}

@Test func backupDatesAndRestoreFolderNames() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Zurich")!
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 15, minute: 0))!
    #expect(SyncCopyTable.restoreFolderName(date: now, calendar: calendar) == "17 Dec 2026")
    // Today and yesterday keep the relative day, as the frame's rows do.
    let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 3, minute: 12))!
    let yesterday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 2, minute: 47))!
    let monday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 3, minute: 5))!
    #expect(SyncCopyTable.backupDate(today, now: now, calendar: calendar).hasPrefix("Today, "))
    #expect(SyncCopyTable.backupDate(today, now: now, calendar: calendar).contains("3:12"))
    #expect(SyncCopyTable.backupDate(yesterday, now: now, calendar: calendar).hasPrefix("Yesterday, "))
    #expect(SyncCopyTable.backupDate(monday, now: now, calendar: calendar) == "Monday 14 Dec, 3:05")
}

@Test func deviceStorageThreshold() {
    #expect(DeviceStorage.isNearlyFull(freeBytes: 100 * 1024 * 1024))
    #expect(!DeviceStorage.isNearlyFull(freeBytes: 200 * 1024 * 1024))
    #expect(!DeviceStorage.isNearlyFull(freeBytes: nil))
}

// MARK: - B7 backup and restore

@Test @MainActor func backupAndRestoreNeverOverwrite() async throws {
    let store = try freshStore(), backups = testTempURL("MarginBackups")
    let a = try store.createNotebook(title: "Field Notes", paper: .lined, coverColor: .inkBlue)
    let b = try store.createNotebook(title: "Lab Notes", paper: PaperStyle(pattern: .grid), coverColor: .black)
    _ = try store.createFolder(name: "University")
    let entry = try await BackupStore.make(from: store, at: backups, now: Date(timeIntervalSince1970: 1_797_000_000))
    #expect(entry.documents == 2)
    #expect(entry.folders == 1)
    #expect(entry.bytes > 0)
    let listed = BackupStore.list(in: backups)
    #expect(listed.count == 1)
    #expect(listed.first?.id == entry.id)
    // Change one notebook after the backup, then restore: a new folder with copies; originals untouched.
    try store.renameNotebook(a.id, to: "Field Notes (changed)")
    let result = try await BackupStore.restore(entry, from: backups, into: store, now: Date(timeIntervalSince1970: 1_797_500_000))
    #expect(result.restored == 2)
    #expect(result.failed.isEmpty)
    #expect(SyncCopyTable.restoreDoneText(restored: 1, folder: "R", failed: ["Bad"]) == "Restored 1 document into “R”. Couldn’t restore: Bad.")
    #expect(result.folder.hasPrefix("Restored "))
    let restoredFolder = store.folders.first { $0.name == result.folder }
    #expect(restoredFolder != nil)
    let inFolder = store.notebooks(inFolder: restoredFolder?.id)
    #expect(inFolder.map(\.title).sorted() == ["Field Notes", "Lab Notes"])
    // Original documents still there with their own ids, and new ids for the copies.
    #expect(store.notebooks.contains { $0.id == a.id && $0.title == "Field Notes (changed)" })
    #expect(store.notebooks.contains { $0.id == b.id })
    #expect(Set(inFolder.map(\.id)).isDisjoint(with: [a.id, b.id]))
    // Restoring the same backup again makes a second folder, never reusing the first.
    let again = try await BackupStore.restore(entry, from: backups, into: store, now: Date(timeIntervalSince1970: 1_797_500_000))
    #expect(again.folder != result.folder)
    #expect(store.folders.contains { $0.name == again.folder })
}

@Test @MainActor func backupOfAnEmptyLibraryIsRefused() async throws {
    let store = try freshStore(), backups = testTempURL("MarginBackups")
    await #expect(throws: BackupStore.BackupError.noDocuments) {
        try await BackupStore.make(from: store, at: backups)
    }
    #expect(BackupStore.list(in: backups).isEmpty)
}

@Test func backupDateInThirteenthMonth() throws {
    let cal = Calendar(identifier: .hebrew)
    let date = try #require(cal.date(from: DateComponents(year: 5784, month: 13, day: 5)))
    #expect(cal.component(.month, from: date) == 13)
    #expect(SyncCopyTable.backupDate(date, now: .distantFuture, calendar: cal).contains("5"))
}

@Test @MainActor func incompleteBackupReportsLoss() async throws {
    let store = try freshStore()
    let fm = FileManager.default
    let backups = testTempURL("MarginBackups")
    for title in ["A", "B"] { _ = try store.createNotebook(title: title, coverColor: .black) }
    let entry = try await BackupStore.make(from: store, at: backups)
    let source = backups.appending(path: entry.id)
    let bundles = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil).filter { $0.pathExtension == "marginexport" }
    try #require(bundles.count == 2)
    try fm.removeItem(at: bundles[0])
    let page = bundles[1].appending(path: "pages/1.json")
    var json = try readJSON(page)
    json["unreadable"] = true
    try writeJSON(json, to: page)
    let result = try await BackupStore.restore(entry, from: backups, into: store)
    #expect(result.restored == 1)
    #expect(result.failed.first?.contains(bundles[0].lastPathComponent) == true)
    #expect(result.warnings.first?.contains("blank: 1") == true)
    try fm.removeItem(at: source)
    await #expect(throws: Error.self) { try await BackupStore.restore(entry, from: backups, into: store) }
}

// MARK: - Recovered copies

@Test func recoveryNoticeNamesTheDeletedNotebook() {
    let named = RecoveryNotice(id: UUID(), copyID: UUID(), copyTitle: "Lab Notes (Recovered)")
    #expect(named.originalTitle == "Lab Notes")
    #expect(RecoveryNotice.message([named]) == "“Lab Notes” was deleted on another device. Your changes were kept in “Lab Notes (Recovered)”.")
    let renamed = RecoveryNotice(id: UUID(), copyID: UUID(), copyTitle: "My copy")
    #expect(renamed.originalTitle == nil)
    #expect(RecoveryNotice.message([renamed]) == "A notebook was deleted on another device. Your changes were kept in “My copy”.")
    #expect(RecoveryNotice(id: UUID(), copyID: UUID(), copyTitle: " (Recovered)").originalTitle == nil)
    #expect(RecoveryNotice.message([named, renamed]) == "Your changes to 2 notebooks deleted on other devices were kept in copies.")
}
