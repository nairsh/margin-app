import Foundation

/// N14 Recently Deleted: a trashed notebook is deleted permanently 30 days after this device first saw it trashed
/// (purge, ADR-015). The labels count from `deletedAt`, the trashing device's clock.
/// The labels are the Figma N14 copy ("Deleted today", "4 days left").
public enum TrashRetention {
    /// Days a trashed notebook keeps before it is purged.
    public static let days = 30

    /// Why an open notebook closed. `withRecording`: a recording made in it was just saved.
    public static func closedNotice(title: String, withRecording: Bool) -> String {
        "“\(title)” is in Recently Deleted, so it was closed." + (withRecording ? recordingNotice : "")
    }
    /// The user moved it there in this window; shown with Undo.
    public static func movedNotice(title: String, withRecording: Bool) -> String {
        "“\(title)” moved to Recently Deleted." + (withRecording ? recordingNotice : "")
    }
    /// Documents came back from Recently Deleted. `folders`: the names of the folders they went to, nil for Home.
    public static func restoredNotice(titles: [String], folders: Set<String?>) -> String {
        let what = titles.count == 1 ? "“\(titles[0])”" : "\(titles.count) documents"
        guard folders.count == 1, let folder = folders.first else { return "\(what) restored." }
        return "\(what) restored to \(folder.map { "“\($0)”" } ?? "Home")."
    }
    private static var recordingNotice: String {
        " Its recording was saved in it. Both are deleted after \(days) days, unless you restore the notebook."
    }

    /// Another device trashed a notebook that is recording here.
    public static func waitingNotice(title: String) -> String {
        "“\(title)” was deleted on another device. It closes when you stop recording."
    }

    /// An image or PDF finished loading after its notebook was trashed.
    public static func droppedImportNotice(title: String) -> String {
        "Nothing was added, because “\(title)” is in Recently Deleted."
    }

    /// When a notebook trashed at `deletedAt` is deleted permanently.
    static func purgeDate(deletedAt: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: days, to: deletedAt) ?? deletedAt.addingTimeInterval(TimeInterval(days * 86_400))
    }

    /// Whole days until the permanent deletion ("30 days left" for something deleted today), never below 0.
    public static func daysLeft(deletedAt: Date, now: Date = .now, calendar: Calendar = .current) -> Int {
        let left = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: purgeDate(deletedAt: deletedAt, calendar: calendar))).day ?? 0
        return max(0, left)
    }

    /// "today", "yesterday", "2 days ago" … "last week" for 7–13 days, then "N days ago" (Figma N14).
    public static func ago(deletedAt: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: deletedAt),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: return "today"
        case 1: return "yesterday"
        case 2...6: return "\(days) days ago"
        case 7...13: return "last week"
        default: return "\(days) days ago"
        }
    }
}

/// What a window does with an open notebook that is in the trash (`LibraryStore.closeTrashedEditor`).
public enum TrashedEditor: Equatable, Sendable {
    /// It stays open: it was edited after the trash, or its text couldn't be saved.
    case keep
    /// It stays open until the stroke or the recording ends. Ask again then.
    case wait
    case close(trashedHere: Bool)
}

/// One entry of .sync/trash-seen.json. Local to this device, never synced.
struct TrashSighting: Codable, Equatable {
    var deletedAt: Date
    var seenAt: Date
}

extension LibraryStore {
    private var trashSeenURL: URL { rootURL.appending(path: ".sync/trash-seen.json") }

    /// The sightings, read from disk on first use. An unreadable file starts over, which only delays purges.
    private func loadedTrashSightings() -> [UUID: TrashSighting] {
        if let trashSightings { return trashSightings }
        let all = (try? Layout.readIfExists(trashSeenURL).flatMap { try JSONDecoder().decode([UUID: TrashSighting].self, from: $0) }) ?? [:]
        trashSightings = all
        return all
    }

    /// When this device first saw `id` trashed at `deletedAt`: `now` if it hadn't. `deletedAt` may come from another
    /// device's clock, so the automatic purge counts from this local date. A new `deletedAt` (trashed again) starts
    /// over. In memory only; `saveTrashSightings` writes it.
    private func noteTrashSeen(_ id: UUID, deletedAt: Date, now: Date) -> Date {
        if let sighting = loadedTrashSightings()[id], sighting.deletedAt == deletedAt { return sighting.seenAt }
        trashSightings?[id] = TrashSighting(deletedAt: deletedAt, seenAt: now)
        return now
    }

    /// A failed write only restarts the clocks at the next launch.
    private func saveTrashSightings() {
        try? FileManager.default.createDirectory(at: trashSeenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Layout.write(loadedTrashSightings(), to: trashSeenURL)
    }

    /// Records that a trashed notebook was saved. Writes only when the sighting is new.
    func trashSeen(_ id: UUID, deletedAt: Date) {
        let before = loadedTrashSightings()[id]
        _ = noteTrashSeen(id, deletedAt: deletedAt, now: .now)
        if trashSightings?[id] != before { saveTrashSightings() }
    }

    /// N14: permanently deletes everything that has been in the trash longer than the retention period.
    /// Called once at launch; a failure never blocks the library from opening. Reads the sightings once and writes
    /// them at most once, at the end, also when a purge fails part-way.
    public func purgeExpiredTrash(now: Date = .now, calendar: Calendar = .current) throws {
        let cutoff = calendar.date(byAdding: .day, value: -TrashRetention.days, to: now) ?? now
        let before = loadedTrashSightings()
        defer {
            trashSightings = loadedTrashSightings().filter { needsTrashSighting($0.key) }
            if trashSightings != before { saveTrashSightings() }
        }
        try purgeTrash(before: cutoff) { noteTrashSeen($0, deletedAt: $1, now: now) }
    }

    /// Still in the trash, or on disk but not readable now (dropping its date would restart its 30 days).
    private func needsTrashSighting(_ id: UUID) -> Bool {
        if let summary = summaries[id] { return summary.deletedAt != nil }
        return FileManager.default.fileExists(atPath: Layout.package(rootURL, id).path)
    }

    /// Purges the trashed notebooks whose `since(id, deletedAt)` is before `cutoff`. The index only lists the
    /// candidates: it can be stale (a restore whose index write failed), so each notebook itself must still say it
    /// is trashed. One that can't be read is kept.
    func purgeTrash(before cutoff: Date, since: (UUID, Date) -> Date) throws {
        try withOneIndexWrite {
            for s in trashedNotebooks {
                let open = openDocument(s.id)?.notebook
                guard let notebook = try? open ?? Layout.readNotebook(Layout.package(rootURL, s.id)) else { continue }
                // Before `didSave`, which then finds the sighting noted and writes no file of its own.
                let expired = notebook.deletedAt.map { since(s.id, $0) < cutoff } ?? false
                if notebook.deletedAt != s.deletedAt { didSave(notebook) }   // repair the stale index
                if expired { try purgeNotebook(s.id) }
            }
        }
    }

    /// "Move…" (T3b): each notebook leaves `source`, the folder it was moved from, for `folderID`, and stays in any
    /// other folder it also shows in. Moved from a place that is no folder of it (Home, a tag), or to the top level
    /// (`folderID` nil, "in no folder"), it leaves all of them. A folder this device doesn't know yet (synced ahead of
    /// its library.json) always stays: dropping it here would remove it on every device.
    public func moveNotebooks(_ ids: Set<UUID>, toFolder folderID: Folder.ID?, from source: Folder.ID? = nil) throws {
        let live = Set(folders.map(\.id))
        try withOneIndexWrite {
            for id in ids {
                guard let summary = summaries[id] else { continue }
                let left: Set<Folder.ID> = if let source, folderID != nil, summary.folderIDs.contains(source) { [source] } else { live }
                try moveNotebook(id, toFolders: summary.folderIDs.subtracting(left).union(folderID.map { [$0] } ?? []))
            }
        }
    }

    /// Undoes one notebook's part of `moveNotebooks`, which took it from the folders `old` to `new`. Only that change:
    /// a folder added since, here or on another device, stays.
    public func undoMove(_ id: UUID, from old: Set<Folder.ID>, to new: Set<Folder.ID>) throws {
        guard let now = summary(id)?.folderIDs else { return }   // deleted since
        try moveNotebook(id, toFolders: now.subtracting(new.subtracting(old)).union(old.subtracting(new)))
    }

    /// Decides about an editor on screen whose notebook is in the trash, and runs its last edit when it may close:
    /// `lastEdit` commits the open text box, false when it couldn't.
    ///
    /// An edit newer than the trash brings a notebook back (docs/sync.md). For a trash from another device that stands:
    /// words typed here win, and trashing again could override a restore or new ink there that hasn't arrived yet.
    /// A trash from this device (any window) is the user's own last word, so the notebook is trashed again after the
    /// edit, with the words inside. If that can't be written now, it is an unsaved change like any other.
    /// `busy`: a stroke or a recording is running. A trash from another device doesn't cut it off.
    /// Also for one the user put away while it waited: its document may be saved and gone by now.
    public func closeTrashedEditor(_ id: UUID, busy: Bool, lastEdit: () -> Bool) -> TrashedEditor {
        guard summaries[id]?.deletedAt != nil else { return .keep }
        guard let document = openDocument(id) else { return .close(trashedHere: false) }
        let here = wasTrashedHere(document.notebook)
        if !here {
            guard document.notebook.deletedAt != nil else { return .keep }   // edited since; its save makes it live again
            if busy { return .wait }
        }
        guard lastEdit() else { return .keep }
        if document.notebook.deletedAt == nil {
            guard here else { return .keep }
            try? trashNotebook(id)
        }
        return .close(trashedHere: here)
    }

    /// A trashed notebook's title (`summary` knows only live ones). nil when it isn't in the trash.
    public func trashedTitle(_ id: UUID) -> String? {
        summaries[id].flatMap { $0.deletedAt == nil ? nil : $0.title }
    }

    /// A recording was saved here, in this run, while the notebook was in the trash, and it is still there. Told by
    /// its stamp, so deleting another recording, or one that arrives from another device, makes no difference.
    public func recordedInTrash(_ id: UUID) -> Bool {
        guard let notebook = try? openDocument(id)?.notebook ?? Layout.readNotebook(Layout.package(rootURL, id)),
              notebook.deletedAt != nil, let trashed = notebook.sync?.stamps["trash"],
              let items: [RecordingState] = try? sidecar(id) else { return false }
        return items.contains { item in
            guard item.deletedAt == nil, let created = item.stamps["created"] else { return false }
            return created > trashed && created.replica == sync.clock.replica
        }
    }

    /// A stamp names the app launch that made it, and no editor outlives a launch.
    private func wasTrashedHere(_ notebook: Notebook) -> Bool {
        notebook.sync?.stamps["trash"].map { $0.replica == sync.clock.replica } ?? true
    }

    /// T3a Delete: every notebook goes to Recently Deleted (restorable, keeps its folders).
    public func trashNotebooks(_ ids: Set<UUID>) throws {
        try withOneIndexWrite { for id in ids where summaries[id]?.deletedAt == nil { try trashNotebook(id) } }
    }

    /// N14 Restore for a selection: each notebook goes back to the folders it was in.
    public func restoreNotebooks(_ ids: Set<UUID>) throws {
        try withOneIndexWrite { for id in ids where summaries[id]?.deletedAt != nil { try restoreNotebook(id) } }
    }

    /// T3a Favorite: favorites all of them, or, when every one already is, removes the favorite from all.
    public func toggleFavorite(_ ids: Set<UUID>) throws {
        let live = ids.compactMap { summaries[$0] }
        let value = !live.allSatisfy(\.isFavorite)
        try withOneIndexWrite { for summary in live where summary.isFavorite != value { try setFavorite(summary.id, value) } }
    }

    /// T3a Tag: adds `tagID` to every notebook, or, when every one already has it, takes it off all.
    public func toggleTag(_ tagID: Tag.ID, on ids: Set<UUID>) throws {
        let live = ids.compactMap { summaries[$0] }
        try setTag(tagID, on: !live.allSatisfy { $0.tagIDs.contains(tagID) }, for: ids)
    }

    /// Puts a tag on every notebook, or takes it off. Only the notebooks' own tags: a page that has the tag keeps it.
    public func setTag(_ tagID: Tag.ID, on: Bool, for ids: Set<UUID>) throws {
        try withOneIndexWrite {
            for summary in ids.compactMap({ summaries[$0] }) where summary.tagIDs.contains(tagID) != on {
                try setTags(summary.id, on ? summary.tagIDs.union([tagID]) : summary.tagIDs.subtracting([tagID]))
            }
        }
    }

    /// Deletes notebooks in the trash forever. One that was restored meanwhile, here or on another device, stays.
    public func purgeTrashed(_ ids: Set<UUID>) throws {
        try withOneIndexWrite { for id in ids where trashedTitle(id) != nil { try purgeNotebook(id) } }
    }
}
