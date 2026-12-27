import Foundation

// Sync and storage state copy (package P8e, V3.5 freeze). Every user-facing string for these states lives here so
// the views stay thin and the tests pin the frozen wording. Copy rule (engineering handoff, "Copy rule for every
// state"): describe the situation and the next action. Never claim that work was saved, backed up or will resume
// until engineering has validated that behaviour.

/// What a document card, sidebar row or editor shows for sync and storage. Raw values are stable keys for the
/// views and the screenshot states.
public enum SyncCopyTable {
    // MARK: SyncStatus (sidebar footer, S2a)
    public static let synced = "Synced"
    public static let syncing = "Syncing…"
    public static let offline = "Offline · syncing paused"
    public static let iCloudFull = "iCloud is full"
    public static let syncProblem = "Sync problem"

    // MARK: SyncStatus.message — the full sentence for VoiceOver and the sync menu (unchanged wording).
    public static let syncedMessage = "Synced with iCloud"
    public static let syncingMessage = "Syncing changes…"
    public static let offlineMessage = "Offline: changes are saved on this device"
    public static let quotaMessage = "Sync error: iCloud storage is full"
    public static let accountChangedMessage = "Sync paused: a different iCloud account signed in"
    public static let offMessage = "Sync off: iCloud not set up"
    /// The sync status popover's footer line.
    public static let syncPopoverLocalFirst = "Your notes are always saved on this device first."
    public static func otherMessage(_ reason: String) -> String { "Sync error: \(reason)" }

    // MARK: S2a — offline (sidebar footer + library toast; the toast is the frozen copy)
    public static let offlineToast = "You’re offline. Syncing is paused until you reconnect."
    public static let offlineBanner = offlineToast

    // MARK: B6 — sync error in the editor (iCloud full)
    public static let bannerICloudFull = "iCloud storage is full. Changes can’t upload to iCloud until you free up space."
    public static let bannerManageICloud = "Manage Storage"
    public static let bannerManageStorage = "Manage Storage"
    public static let bannerPagesDeleted = "Pages with changes were deleted on another device."
    public static let bannerReviewRestore = "Review & Restore"
    public static func bannerDeviceStorageFull(_ device: String) -> String {
        "\(device) storage is full. Free up space to keep editing."
    }

    // MARK: B7 — restore from backup
    public static let restoreTitle = "Restore from Backup"
    public static let restoreCancel = "Cancel"
    public static let restoreConfirm = "Restore"
    public static let restoreChooseBackup = "CHOOSE A BACKUP"
    public static let restoreBackupLocation = "BACKUP LOCATION"
    public static let restoreNoFolder = "No folder chosen"
    public static let restoreChoose = "Choose…"
    public static let restoreChange = "Change…"
    public static let restoreBackupsEmpty = "No backups in this folder"
    public static let restoreChooseFolder = "Choose the folder that holds your backups."
    public static let restoreInfoPrefix = "Restores into a new folder “Restored "
    public static let restoreInfoSuffix = "”. Nothing in your library is replaced or deleted. When it finishes, a report lists anything that couldn’t be restored."
    public static let restoreFailed = "The backup couldn’t be restored."
    public static func restoreWorking(_ count: Int) -> String { "Restoring \(count == 1 ? "1 document" : "\(count) documents")…" }
    public static func restoreDoneText(restored: Int, folder: String, failed: [String] = []) -> String {
        let done = "Restored \(restored) \(restored == 1 ? "document" : "documents") into “\(folder)”."
        guard !failed.isEmpty else { return done }
        return done + " Couldn’t restore: " + failed.joined(separator: ", ") + "."
    }
    public static func restoreInfo(folder: String) -> String { restoreInfoPrefix + folder + restoreInfoSuffix }
    public static func restoreFolderName(date: Date, calendar: Calendar = .current) -> String {
        format(date, calendar: calendar, pattern: "d MMM y")
    }
    /// "214 documents · 18 folders · 1.8 GB" — the backup row's meta line.
    public static func backupMeta(documents: Int, folders: Int, bytes: Int64) -> String {
        let docs = documents == 1 ? "1 document" : "\(documents) documents"
        let folds = folders == 1 ? "1 folder" : "\(folders) folders"
        return "\(docs) · \(folds) · \(byteText(bytes))"
    }
    /// "1.8 GB", "214 MB", "3 KB".
    static func byteText(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    /// "Today, 03:12", "Yesterday, 02:47", "Monday 14 Dec, 03:05" — a backup's title.
    public static func backupDate(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let time = String(format: "%d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
        if calendar.isDate(date, inSameDayAs: now) { return "Today, \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday, \(time)"
        }
        return format(date, calendar: calendar, pattern: "EEEE d MMM, H:mm")
    }

    private static func format(_ date: Date, calendar: Calendar, pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

/// Free space on the device, for the "storage is full" banner. Below 200 MB a large PDF or a burst of edits can fail.
public enum DeviceStorage {
    static let lowThreshold: Int64 = 200 * 1024 * 1024

    public static func isNearlyFull(freeBytes: Int64?) -> Bool {
        guard let freeBytes else { return false }
        return freeBytes < lowThreshold
    }
}
