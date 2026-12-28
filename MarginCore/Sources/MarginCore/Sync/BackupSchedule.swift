import CryptoKit
import Foundation

/// What the automatic backup of this device did last; kept in the device's settings.
public struct BackupStatus: Codable, Equatable, Sendable {
    /// When the newest backup was made, and what it holds.
    public var madeAt: Date?
    public var documents = 0
    public var problems: [String] = []
    /// `BackupSchedule.stamp` of the library then: an unchanged library isn't copied again.
    public var stamp: String?
    /// When it last worked: a backup was made, or nothing had changed since the last one.
    public var checkedAt: Date?
    public var triedAt: Date?
    /// Why the last try failed; nil after one that worked.
    public var failure: String?
    /// The first day of automatic backups, for `BackupSchedule.isOverdue` while none has worked.
    public var startedAt: Date?

    public init() {}
}

/// When a backup is due: once a day. Pure, so the rules are tested without a folder or a clock.
public enum BackupSchedule {
    public static let keepChoices = [3, 7, 14]
    public static let defaultKeep = 7
    /// After a failed try (a disk that isn't connected) the next automatic one waits this long.
    static let retry: TimeInterval = 3600
    static let overdue: TimeInterval = 7 * 86_400

    public static func isDue(_ status: BackupStatus, now: Date = .now, calendar: Calendar = .current) -> Bool {
        if let checked = status.checkedAt, checked <= now, calendar.isDate(checked, inSameDayAs: now) { return false }
        if status.failure != nil, let tried = status.triedAt, tried <= now, now.timeIntervalSince(tried) < retry { return false }
        return true
    }

    /// Nothing has worked for a week, whether it failed or never got to its end: worth saying outside Settings. Ask after
    /// a try, not before: the app may not have been opened for a week.
    public static func isOverdue(_ status: BackupStatus, now: Date = .now) -> Bool {
        guard let since = status.checkedAt ?? status.startedAt else { return false }
        return now.timeIntervalSince(since) > overdue
    }

    /// Changes whenever a backup would: a document edited, renamed, moved, added or deleted, a recording or a flashcard
    /// added, or a folder or tag changed. The file dates cover what doesn't touch the notebook's own date: ink that
    /// arrives from another device after its page did, a tag taken off a page, recordings and flashcards.
    @MainActor public static func stamp(of library: LibraryStore) -> String {
        var sha = SHA256()
        for n in library.notebooks.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            sha.update(data: Data("\(n.id) \(n.modifiedAt.timeIntervalSinceReferenceDate) \(n.title) \(n.folderIDs.map(\.uuidString).sorted()) \(n.tagIDs.map(\.uuidString).sorted()) \(n.isFavorite)".utf8))
            for file in ["notebook.json", RecordingState.fileName, CardState.fileName] {
                let url = Layout.package(library.rootURL, n.id).appending(path: file)
                let changed = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                sha.update(data: Data(" \(changed?.timeIntervalSinceReferenceDate ?? 0)\n".utf8))
            }
        }
        for f in library.folders { sha.update(data: Data("\(f.id) \(f.name) \(String(describing: (f.parentID, f.color, f.symbol)))\n".utf8)) }
        for t in library.tags { sha.update(data: Data("\(t.id) \(t.name) \(String(describing: t.color))\n".utf8)) }
        return sha.finalize().hex
    }
}
