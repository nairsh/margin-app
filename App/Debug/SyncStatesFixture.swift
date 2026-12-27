#if DEBUG
import Foundation
import MarginCore

/// The sync and storage states (S2a, B6, B7) for UI tests: `-MarginSyncFixture <name>`, only in a disposable library.
@MainActor enum SyncStatesFixture {
    static func seed(shared: SharedLibrary) throws {
        // A fresh disposable library has only the fixtures; never re-seed on a resume.
        guard !TestHooks.current.resume else { return }
        switch TestHooks.current.syncFixture {
        // No CloudKit engine in the test build, so the status is set directly.
        case "sync-offline": shared.syncOverride = .offline
        case "editor-icloud-full": shared.syncOverride = .error(.quotaExceeded)
        case "library-restore-backup": try seedBackups(shared)
        default: break
        }
    }

    private static func makeNotebook(_ library: LibraryStore, title: String, paper: PaperStyle) throws -> NotebookSummary {
        let summary = try library.createNotebook(title: title, paper: paper, coverColor: .inkBlue)
        let doc = try library.openNotebook(summary.id)
        try doc.apply(.add(SharedLibrary.demoStrokes), to: doc.notebook.pages[0].id)
        try doc.save()
        return summary
    }

    /// B7: a backup location with three backups, shown through the sheet. The backups are real `.marginexport`
    /// bundles made from a scratch library, so restoring them really imports copies.
    private static func seedBackups(_ shared: SharedLibrary) throws {
        let library = shared.library
        _ = try makeNotebook(library, title: "Field Notes", paper: .lined)
        _ = try makeNotebook(library, title: "Lab Notes", paper: PaperStyle(pattern: .grid))
        _ = try library.createFolder(name: "University")
        let location = library.rootURL.appending(path: "Margin Backups", directoryHint: .isDirectory)
        shared.backupLocationOverride = location
        Task { @MainActor in
            // Three timed backups, newest first: today 03:12, yesterday 02:47 and Monday 14 Dec 03:05.
            let calendar = Calendar.current
            let now = Date()
            let today = calendar.date(bySettingHour: 3, minute: 12, second: 0, of: now) ?? now
            let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.date(bySettingHour: 2, minute: 47, second: 0, of: now) ?? now) ?? now
            let monday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 3, minute: 5)) ?? now
            // A scratch library holds the "backed up" content, so the three snapshots differ in size and count the
            // way the frame's rows do (214 / 213 / 209 documents).
            let scratch = LibraryStore(rootURL: library.rootURL.appending(path: ".backup-source-\(UUID().uuidString)", directoryHint: .isDirectory))
            try scratch.load()
            for i in 1...24 {
                let name = ["Field Notes", "Lab Notes", "Reading List", "Math Notes", "Lecture 3", "Chemistry"][i % 6]
                _ = try makeNotebook(scratch, title: "\(name) \(i)", paper: i % 2 == 0 ? .lined : PaperStyle(pattern: .grid))
            }
            for i in 0..<2 { _ = try scratch.createFolder(name: ["University", "Personal"][i]) }
            _ = try await BackupStore.make(from: scratch, at: location, now: today, calendar: calendar)
            _ = try await BackupStore.make(from: scratch, at: location, now: yesterday, calendar: calendar)
            try scratch.renameNotebook(scratch.notebooks.first!.id, to: "Field Notes")
            _ = try await BackupStore.make(from: scratch, at: location, now: monday, calendar: calendar)
            // Restore the real library from "Backup 17 Dec 2026", which the sheet lists third.
            try? FileManager.default.removeItem(at: scratch.rootURL)
            NotificationCenter.default.post(name: .backupLocationChanged, object: nil)
        }
    }
}
#endif
