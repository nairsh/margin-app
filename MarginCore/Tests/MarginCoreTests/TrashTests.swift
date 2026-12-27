import Foundation
import Testing
@testable import MarginCore

// N14 trash retention labels and purge, and the T3b bulk move (docs/UI/implementation-plan.md, phase 4b).

private var gregorian: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Zurich")!
    return calendar
}

@Test func daysLeftCountsDownFromThirty() {
    let now = gregorian.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 15, minute: 41))!
    func deleted(_ daysAgo: Int, hour: Int = 9) -> Date {
        gregorian.date(from: DateComponents(year: 2026, month: 12, day: 18 - daysAgo, hour: hour))!
    }
    #expect(TrashRetention.daysLeft(deletedAt: deleted(0), now: now, calendar: gregorian) == 30)
    #expect(TrashRetention.daysLeft(deletedAt: deleted(2), now: now, calendar: gregorian) == 28)
    #expect(TrashRetention.daysLeft(deletedAt: deleted(26), now: now, calendar: gregorian) == 4)
    #expect(TrashRetention.daysLeft(deletedAt: deleted(29), now: now, calendar: gregorian) == 1)
    #expect(TrashRetention.daysLeft(deletedAt: deleted(30), now: now, calendar: gregorian) == 0)
    // Overdue (a device that was off) never shows a negative count.
    #expect(TrashRetention.daysLeft(deletedAt: deleted(45), now: now, calendar: gregorian) == 0)
    // Late in the day still counts as the full day.
    #expect(TrashRetention.daysLeft(deletedAt: deleted(1, hour: 23), now: now, calendar: gregorian) == 29)
}

@Test func agoLabelsMatchTheDesign() {
    let now = gregorian.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 15, minute: 41))!
    func deleted(_ daysAgo: Int) -> Date {
        gregorian.date(from: DateComponents(year: 2026, month: 12, day: 18 - daysAgo, hour: 10))!
    }
    #expect(TrashRetention.ago(deletedAt: deleted(0), now: now, calendar: gregorian) == "today")
    #expect(TrashRetention.ago(deletedAt: deleted(1), now: now, calendar: gregorian) == "yesterday")
    #expect(TrashRetention.ago(deletedAt: deleted(2), now: now, calendar: gregorian) == "2 days ago")
    #expect(TrashRetention.ago(deletedAt: deleted(6), now: now, calendar: gregorian) == "6 days ago")
    #expect(TrashRetention.ago(deletedAt: deleted(7), now: now, calendar: gregorian) == "last week")
    #expect(TrashRetention.ago(deletedAt: deleted(13), now: now, calendar: gregorian) == "last week")
    #expect(TrashRetention.ago(deletedAt: deleted(26), now: now, calendar: gregorian) == "26 days ago")
}

@Test @MainActor func purgeExpiredTrashDeletesOnlyWhatIsOldEnough() throws {
    let store = try freshStore()
    let a = try store.createNotebook(title: "Recent", coverColor: .inkBlue)
    let b = try store.createNotebook(title: "Old", coverColor: .inkBlue)
    try store.trashNotebook(a.id)
    try store.trashNotebook(b.id)
    #expect(store.trashedNotebooks.count == 2)

    // Nothing is old enough yet.
    try store.purgeExpiredTrash()
    #expect(store.trashedNotebooks.count == 2)

    // 31 days later both are gone for good.
    try store.purgeExpiredTrash(now: .now.addingTimeInterval(31 * 86_400))
    #expect(store.trashedNotebooks.isEmpty)
    #expect(store.notebooks.isEmpty)
}

@Test @MainActor func purgeKeepsARestoredNotebookWhenTheIndexIsStale() throws {
    let store = try freshStore(), root = store.rootURL
    let a = try store.createNotebook(title: "Restored", coverColor: .inkBlue)
    try store.trashNotebook(a.id)
    let indexURL = root.appending(path: "index.bin")
    let stale = try Data(contentsOf: indexURL)
    try store.restoreNotebook(a.id)
    try stale.write(to: indexURL, options: .atomic)   // as if the restore's index write never landed

    let relaunched = try freshStore(root)
    #expect(relaunched.trashedNotebooks.map(\.id) == [a.id], "the stale index is trusted on load")
    try relaunched.purgeExpiredTrash(now: .now.addingTimeInterval(31 * 86_400))
    #expect(relaunched.notebooks.map(\.id) == [a.id])
    #expect(relaunched.trashedNotebooks.isEmpty)
}

@Test @MainActor func purgeCountsFromWhenThisDeviceSawTheTrash() throws {
    let (sa, a, sb, b, _) = try twoDevices()
    let id = a.notebook.id
    // B's clock is 40 days behind.
    try sb.updateNotebook(id) { $0.deletedAt = .now.addingTimeInterval(-40 * 86_400) }
    _ = try push(sb, b, into: sa, a)
    try a.save()
    #expect(sa.trashedNotebooks.map(\.id) == [id])

    try sa.purgeExpiredTrash(now: .now)
    #expect(sa.trashedNotebooks.map(\.id) == [id])

    // The first sighting survives a relaunch.
    let relaunched = try freshStore(sa.rootURL)
    try relaunched.purgeExpiredTrash(now: .now.addingTimeInterval(31 * 86_400))
    #expect(relaunched.trashedNotebooks.isEmpty)
}

private func sightingsURL(_ root: URL) -> URL { root.appending(path: ".sync/trash-seen.json") }
private func sightings(_ root: URL) throws -> [UUID: TrashSighting] {
    try JSONDecoder().decode([UUID: TrashSighting].self, from: Data(contentsOf: sightingsURL(root)))
}

@Test @MainActor func aPurgePassReadsTheSightingsOnceAndWritesThemOnce() throws {
    let store = try freshStore(), root = store.rootURL
    let ids = try (0..<3).map { try store.createNotebook(title: "N\($0)", coverColor: .inkBlue).id }
    try store.trashNotebooks(Set(ids))
    let now = Date.now

    // Nobody has seen them on this device, and the file can't be written: a directory is in its place. A pass that
    // went back to the file for each notebook would find no date the second time.
    _ = try DamagedFile.blocked(sightingsURL(root))
    let blocked = try freshStore(root)
    try blocked.purgeExpiredTrash(now: now)
    #expect(blocked.trashedNotebooks.count == 3)
    try blocked.purgeExpiredTrash(now: now.addingTimeInterval(31 * 86_400))
    #expect(blocked.trashedNotebooks.isEmpty, "the store kept the dates it noted")

    // A pass that changes nothing doesn't rewrite the file.
    try FileManager.default.removeItem(at: sightingsURL(root))
    let kept = try blocked.createNotebook(title: "Kept", coverColor: .inkBlue).id
    try blocked.trashNotebook(kept)
    let relaunched = try freshStore(root)
    let before = try FileManager.default.attributesOfItem(atPath: sightingsURL(root).path)[.systemFileNumber] as? Int
    try relaunched.purgeExpiredTrash(now: now)
    #expect(try FileManager.default.attributesOfItem(atPath: sightingsURL(root).path)[.systemFileNumber] as? Int == before)
}

@Test @MainActor func aPurgePassDropsSightingsNobodyNeeds() throws {
    let store = try freshStore(), root = store.rootURL
    func make(_ title: String) throws -> UUID {
        try store.createNotebook(title: title, coverColor: .inkBlue).id
    }
    let trashed = try make("Trashed"), restored = try make("Restored"), damaged = try make("Damaged"), purged = try make("Purged")
    try store.trashNotebooks([trashed, restored, damaged, purged])
    let first = try sightings(root)
    #expect(Set(first.keys) == [trashed, restored, damaged, purged])
    try store.restoreNotebook(restored)
    try store.purgeNotebook(purged)
    // Not readable at this launch: its date must survive, or its 30 days would start over.
    let file = try DamagedFile(Layout.notebookFile(Layout.package(root, damaged)))
    removeIndex(root)

    let relaunched = try freshStore(root)
    #expect(relaunched.unreadableNotebookIDs == [damaged])
    try relaunched.purgeExpiredTrash(now: .now.addingTimeInterval(86_400))
    let after = try sightings(root)
    #expect(Set(after.keys) == [trashed, damaged])
    #expect(after[trashed] == first[trashed] && after[damaged] == first[damaged], "the first dates are unchanged")

    try file.repair()
    let repaired = try freshStore(root)
    try repaired.purgeExpiredTrash(now: .now.addingTimeInterval(31 * 86_400))
    #expect(repaired.trashedNotebooks.isEmpty)
    #expect(try sightings(root).isEmpty)
}

/// Trashed, restored and trashed again: the 30 days count from the second time.
@Test @MainActor func trashingAgainStartsANewThirtyDays() throws {
    let store = try freshStore()
    let id = try store.createNotebook(title: "A", coverColor: .inkBlue).id
    let start = Date.now
    func trash(at date: Date) throws {
        try store.updateNotebook(id) { $0.deletedAt = date }
        // As if seen that day: `didSave` notes the real clock.
        store.trashSightings = [id: TrashSighting(deletedAt: date, seenAt: date)]
    }
    try trash(at: start.addingTimeInterval(-40 * 86_400))
    try store.restoreNotebook(id)
    try store.purgeExpiredTrash(now: start.addingTimeInterval(-20 * 86_400))
    #expect(store.trashSightings?.isEmpty == true)
    try store.trashNotebook(id)
    try store.purgeExpiredTrash(now: start)
    #expect(store.trashedNotebooks.map(\.id) == [id])
}

@Test @MainActor func moveNotebooksLeavesOnlyTheFolderItWasMovedFrom() throws {
    let store = try freshStore()
    let school = try store.createFolder(name: "School").id, exam = try store.createFolder(name: "Exam").id
    let archive = try store.createFolder(name: "Archive").id
    let id = try store.createNotebook(title: "A", paper: .blank, pageSize: .a4, coverColor: .inkBlue, folderID: school).id
    func folders() -> Set<UUID>? { store.summary(id)?.folderIDs }

    try store.moveNotebook(id, toFolders: [school, exam])
    try store.moveNotebooks([id], toFolder: archive, from: school)
    #expect(folders() == [archive, exam], "still shown in Exam")
    try store.moveNotebooks([id], toFolder: archive, from: archive)
    #expect(folders() == [archive, exam], "moved to where it is: nothing changes")
    try store.moveNotebooks([id], toFolder: exam, from: archive)
    #expect(folders() == [exam], "into a folder it already shows in")

    try store.moveNotebook(id, toFolders: [school, exam])
    try store.moveNotebooks([id], toFolder: archive, from: archive)
    #expect(folders() == [archive], "the source is no folder of it: it leaves all")
    try store.moveNotebook(id, toFolders: [school, exam])
    try store.moveNotebooks([id], toFolder: nil, from: school)
    #expect(folders() == [], "Documents means in no folder")
}

/// Owner decision, 23 Dec 2026: "Move" from Home leaves every folder, and Undo brings every one of them back.
@Test @MainActor func undoingAMoveFromHomeRestoresEveryFolder() throws {
    let store = try freshStore()
    let school = try store.createFolder(name: "School").id, exam = try store.createFolder(name: "Exam").id
    let archive = try store.createFolder(name: "Archive").id, shared = try store.createFolder(name: "Shared").id
    let id = try store.createNotebook(title: "A", coverColor: .inkBlue, folderID: school).id
    func folders() -> Set<UUID>? { store.summary(id)?.folderIDs }
    try store.moveNotebook(id, toFolders: [school, exam])

    try store.moveNotebooks([id], toFolder: archive)
    #expect(folders() == [archive])
    try store.undoMove(id, from: [school, exam], to: [archive])
    #expect(folders() == [school, exam])

    // To a folder it was in already, and one more folder added before the undo.
    try store.moveNotebooks([id], toFolder: exam)
    #expect(folders() == [exam])
    try store.moveNotebook(id, toFolders: [exam, shared])
    try store.undoMove(id, from: [school, exam], to: [exam])
    #expect(folders() == [school, exam, shared])

    try store.trashNotebook(id)
    try store.undoMove(id, from: [school], to: [exam])
    #expect(store.trashedNotebooks.map(\.id) == [id], "deleted since: it stays deleted")
}

@Test @MainActor func moveNotebooksReplacesMembershipButKeepsUnknownFolders() throws {
    let store = try freshStore()
    let school = try store.createFolder(name: "School")
    let projects = try store.createFolder(name: "Projects")
    let a = try store.createNotebook(title: "A", coverColor: .inkBlue, folderID: school.id)
    let b = try store.createNotebook(title: "B", coverColor: .inkBlue, folderID: school.id)

    try store.moveNotebooks([a.id, b.id], toFolder: projects.id)
    let moved = Set(store.notebooks(inFolder: projects.id).map(\.id))
    #expect(moved == [a.id, b.id])
    #expect(store.notebooks(inFolder: school.id).isEmpty)

    // A folder another device made, whose library.json hasn't arrived here yet, survives the move.
    let elsewhere = UUID()
    try store.moveNotebook(a.id, toFolders: [projects.id, elsewhere])
    try store.moveNotebooks([a.id], toFolder: school.id)
    #expect(store.notebooks.first { $0.id == a.id }?.folderIDs == [school.id, elsewhere])

    // nil = the top level.
    try store.moveNotebooks([a.id, b.id], toFolder: nil)
    #expect(store.notebooks(inFolder: school.id).isEmpty)
    #expect(store.notebooks(inFolder: projects.id).isEmpty)
    #expect(store.notebooks(inFolder: nil).contains { $0.id == b.id })
    #expect(store.notebooks.first { $0.id == a.id }?.folderIDs == [elsewhere])
}

@Test @MainActor func bulkTrashRestorePurgeFavoriteAndTag() throws {
    let store = try freshStore()
    let school = try store.createFolder(name: "School")
    let a = try store.createNotebook(title: "A", coverColor: .inkBlue, folderID: school.id)
    let b = try store.createNotebook(title: "B", coverColor: .inkBlue)
    let c = try store.createNotebook(title: "C", coverColor: .inkBlue)

    try store.toggleFavorite([a.id, b.id])
    #expect(store.notebooks.filter(\.isFavorite).count == 2)
    try store.toggleFavorite([a.id, b.id])
    #expect(store.notebooks.filter(\.isFavorite).isEmpty)
    try store.setFavorite(a.id, true)
    try store.toggleFavorite([a.id, b.id])   // mixed: all become favorites
    #expect(store.notebooks.filter(\.isFavorite).count == 2)

    let exam = try store.createTag(name: "Exam")
    try store.toggleTag(exam.id, on: [a.id, c.id])
    #expect(store.notebooks.filter { $0.tagIDs.contains(exam.id) }.count == 2)
    try store.toggleTag(exam.id, on: [a.id, c.id])
    #expect(store.notebooks.allSatisfy { !$0.tagIDs.contains(exam.id) })

    try store.trashNotebooks([a.id, b.id])
    #expect(store.trashedNotebooks.count == 2)
    #expect(store.notebooks.map(\.id) == [c.id])
    try store.restoreNotebooks([a.id])
    #expect(store.notebooks(inFolder: school.id).map(\.id) == [a.id])   // back in its folder
}

/// A notebook trashed while it is open (THE-25) closes after its open text, its edits and a running recording were
/// saved. All of that must be there when it is restored, and must not take it out of Recently Deleted.
@Test @MainActor func aTrashedNotebookStillTakesTheLastEditsOfItsOpenEditor() async throws {
    let store = try freshStore(), root = store.rootURL
    let (document, page) = try store.newNotebook("Lecture")
    let id = document.notebook.id
    let ink = inkStroke(), text = TextElement(frame: CGRect(x: 0, y: 0, width: 100, height: 30), text: "Half a sentence", fontSize: 17, color: .black)
    let audio = root.appending(path: "recording.m4a")
    try Data("audio".utf8).write(to: audio)

    try document.apply(.add([ink]), to: page)
    try store.trashNotebook(id)
    #expect(store.closeTrashedEditor(id, busy: true) { (try? document.commitTextDraft(text, on: page, original: nil)) != nil }
            == .close(trashedHere: true), "trashed here: a running recording doesn't hold it")
    document.checkpoint()
    #expect(await DocumentSavers(library: store).saver(for: document).save())
    let recording = try store.saveRecording(notebookID: id, fileAt: audio, startedAt: .now, duration: 5, title: "Lecture")
    #expect(!recording.recovered)

    let next = try freshStore(root)
    #expect(next.notebooks.isEmpty && next.trashedNotebooks.map(\.id) == [id])
    try next.restoreNotebook(id)
    #expect(try next.openNotebook(id).content(for: page).elements.map(\.id) == [ink.id, text.id])
    #expect(try next.recordings(in: id).map(\.id) == [recording.recording.id])
}

@Test @MainActor func aNotebookTrashedHereIsTrashedAgainOnlyAfterAnEdit() throws {
    let store = try freshStore(), root = store.rootURL
    let (document, page) = try store.newNotebook("A"), id = document.notebook.id
    let draw = { (try? document.apply(.add([inkStroke()]), to: page)) != nil }
    #expect(store.closeTrashedEditor(id, busy: false, lastEdit: { Issue.record("not trashed"); return true }) == .keep)
    try store.trashNotebook(id)
    let trashed = document.notebook
    #expect(store.closeTrashedEditor(id, busy: false, lastEdit: { false }) == .keep, "its text can't be saved")
    #expect(store.closeTrashedEditor(id, busy: false, lastEdit: { true }) == .close(trashedHere: true))
    #expect(document.notebook == trashed, "no edit: nothing new to sync")
    #expect(draw())   // the stroke being drawn when it was trashed
    #expect(store.closeTrashedEditor(id, busy: false, lastEdit: draw) == .close(trashedHere: true))
    #expect(document.notebook.deletedAt != nil && document.notebook.sync?.isLive == false)
    try store.restoreNotebook(id)
    #expect(try freshStore(root).notebooks.map(\.id) == [id])
}

@Test func theClosedNoticeNamesRecentlyDeletedAndTheRecordingsFate() {
    #expect(TrashRetention.closedNotice(title: "Bio", withRecording: false) == "“Bio” is in Recently Deleted, so it was closed.")
    #expect(TrashRetention.movedNotice(title: "Bio", withRecording: false) == "“Bio” moved to Recently Deleted.")
    let recorded = TrashRetention.closedNotice(title: "Bio", withRecording: true)
    #expect(recorded.contains("Recently Deleted") && recorded.contains("recording") && recorded.contains("30 days"))
}
