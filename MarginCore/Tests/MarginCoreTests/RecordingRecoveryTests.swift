import Foundation
import Testing
@testable import MarginCore

// THE-12: audio files a crash or a failed save left behind. THE-21: which notebooks keep recording.

private let start = Date(timeIntervalSince1970: 1_790_000_000)   // whole seconds, so names round-trip exactly
private let live = UUID(), trashed = UUID(), broken = UUID(), gone = UUID()

private func home(_ id: UUID) -> RecordingRecovery.Home {
    switch id {
    case live: .notebook(id)
    case trashed: .trashed(title: "Old")
    case broken: .unreadable
    default: .gone
    }
}

private func found(_ notebookID: UUID, at date: Date = start, duration: TimeInterval? = 60, bytes: Int = 100) -> RecordingRecovery.Found {
    RecordingRecovery.Found(file: RecordingFile(notebookID: notebookID, at: date), byteCount: bytes, created: nil, duration: duration)
}

// MARK: File name

@Test func recordingFileNameCarriesNotebookRecordingAndTime() throws {
    let file = RecordingFile(notebookID: live, at: start.addingTimeInterval(0.123))
    #expect(file.name.hasPrefix("Recording-\(live.uuidString)-\(file.recordingID.uuidString)-") && file.name.hasSuffix(".m4a"))
    let back = try #require(RecordingFile(name: file.name))
    #expect(back.notebookID == live && back.recordingID == file.recordingID)
    #expect(abs(try #require(back.namedAt).timeIntervalSince(start) - 0.123) < 0.001)
    #expect(back.name == file.name, "the name survives a round trip")
    #expect(RecordingFile(notebookID: live).name != RecordingFile(notebookID: live).name, "two recordings never share a file")
}

@Test func recordingFileNameFromAnOlderVersionHasNoNotebook() throws {
    let id = UUID(), name = "Recording-\(id.uuidString).m4a"
    let old = try #require(RecordingFile(name: name))
    #expect(old.recordingID == id && old.notebookID == nil && old.namedAt == nil)
    #expect(old.name == name)
    #expect(old.startedAt(created: start) == start)
}

@Test func otherFileNamesAreNotRecordings() {
    let a = UUID().uuidString, b = UUID().uuidString
    for name in ["", ".DS_Store", "Recording-.m4a", "Recording-\(a).txt", "Song-\(a).m4a", "Recording-\(a)-\(b).m4a",
                 "Recording-\(a)-\(b)-.m4a", "Recording-\(a)-\(b)-soon.m4a", "Recording-\(a)-nope-12.m4a", "Recording-\(a)x\(b)-12.m4a",
                 "Recording-\(a)-\(b)--5.m4a", "Recording-\(a)-\(b)-99999999999999999999999.m4a", "Recording-é.m4a"] {
        #expect(RecordingFile(name: name) == nil, "\(name)")
    }
}

@Test func recordingStartUsesTheFileDateOnlyWhenItFitsTheName() {
    let file = RecordingFile(notebookID: live, at: start)
    // The recorder puts the first sample's time on the file: a moment after the name was made.
    #expect(file.startedAt(created: start + 0.8) == start + 0.8)
    // A copied or restored file has some other date: the time in the name is close enough.
    #expect(file.startedAt(created: start + 86_400) == start)
    #expect(file.startedAt(created: start - 60) == start)
    #expect(file.startedAt(created: nil) == start)
}

// MARK: Plan

@Test func sweepPlanDecidesPerFile() {
    let mine = found(live), inTrash = found(trashed), unreadable = found(broken), lost = found(gone)
    let old = RecordingRecovery.Found(file: RecordingFile(name: "Recording-\(UUID().uuidString).m4a")!, byteCount: 5, created: start, duration: 3)
    let files = [mine, inTrash, unreadable, lost, old]
    let plan = RecordingRecovery.plan(files, live: [], home: home)
    func decision(_ f: RecordingRecovery.Found) -> RecordingRecovery.Decision? { plan.first { $0.found == f }?.decision }
    #expect(plan.count == files.count)
    #expect(decision(mine) == .attach(to: live))
    #expect(decision(inTrash) == .keep(.notebookTrashed(title: "Old")))
    #expect(decision(unreadable) == .keep(.notebookUnreadable))
    #expect(decision(lost) == .keep(.notebookGone))
    #expect(decision(old) == .keep(.notebookUnknown))
}

@Test func aFileBeingRecordedIsSkippedEvenWhenItLooksDamaged() {
    // Another window's recording: unfinished, so it can't be read yet.
    let running = found(live, duration: nil), crashed = found(live, duration: nil)
    let plan = RecordingRecovery.plan([running, crashed], live: [running.file.name], home: home)
    #expect(plan.first { $0.found == running }?.decision == .skipLive)
    #expect(plan.first { $0.found == crashed }?.decision == .keep(.damaged))
}

@Test func filesWithoutUsableAudioAreKeptNeverAttached() {
    for duration in [nil, 0, -1, .nan, .infinity] as [TimeInterval?] {
        #expect(RecordingRecovery.plan([found(live, duration: duration)], live: [], home: home).map(\.decision) == [.keep(.damaged)])
    }
}

@Test func twoLeftoversOfOneNotebookAttachInTheOrderTheyWereRecorded() {
    let second = found(live, at: start + 100), first = found(live, at: start)
    let plan = RecordingRecovery.plan([second, first], live: [], home: home)
    #expect(plan.map(\.found) == [first, second])
    #expect(plan.map(\.decision) == [.attach(to: live), .attach(to: live)])
}

// MARK: Sweep on disk

@MainActor private struct Rig {
    let root = testTempURL("MarginRecoveryTests")
    let folder: URL
    let store: LibraryStore

    init() throws {
        folder = root.appending(path: "Recordings", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try freshStore(root)
    }

    func notebook(_ title: String = "Lecture") throws -> UUID { try store.createNotebook(title: title, coverColor: .black).id }

    @discardableResult
    func leave(_ notebookID: UUID, at date: Date = start, _ text: String = "audio") throws -> RecordingFile {
        let file = RecordingFile(notebookID: notebookID, at: date)
        try Data("\(text)-\(file.name)".utf8).write(to: folder.appending(path: file.name))
        return file
    }

    func exists(_ file: RecordingFile) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: file.name).path) }

    /// What the App does: list, measure (every file here "lasts" `duration`), recover.
    func sweep(live: Set<String> = [], duration: TimeInterval? = 60) -> RecordingSweep {
        store.recoverRecordings(measured(duration), live: live)
    }
    func measured(_ duration: TimeInterval? = 60) -> [RecordingRecovery.Found] {
        RecordingRecovery.found(in: folder).map { var f = $0; f.duration = duration; return f }
    }
}

@Test @MainActor func leftoverRecordingsReturnToTheirNotebookOnce() throws {
    let rig = try Rig()
    let nb = try rig.notebook()
    let second = try rig.leave(nb, at: start + 100), first = try rig.leave(nb)
    let bytes = try Data(contentsOf: rig.folder.appending(path: first.name))

    let sweep = rig.sweep()
    #expect(sweep.attached.map(\.recording.id) == [first.recordingID, second.recordingID] && sweep.attached.allSatisfy { $0.notebookID == nb })
    #expect(sweep.kept.isEmpty)
    let saved = try rig.store.recordings(in: nb)
    #expect(saved.map(\.id) == [first.recordingID, second.recordingID])
    #expect(saved.map(\.duration) == [60, 60])
    let asset = LibraryStore.assetsURL(rootURL: rig.root, notebookID: nb).appending(path: saved[0].assetID)
    #expect(try Data(contentsOf: asset) == bytes)
    #expect(!rig.exists(first) && !rig.exists(second), "attached files are cleaned up")

    // A second sweep finds nothing, and a relaunch still has both.
    let again = rig.sweep()
    #expect(again.attached.isEmpty && again.kept.isEmpty)
    #expect(try freshStore(rig.root).recordings(in: nb) == saved)
}

@Test @MainActor func aCrashBetweenSavingAndCleaningUpNeverDuplicates() throws {
    let rig = try Rig()
    let nb = try rig.notebook(), file = try rig.leave(nb), url = rig.folder.appending(path: file.name)
    // Saved by Stop, then the app died before removing the file.
    let saved = try rig.store.addRecording(notebookID: nb, fileAt: url, startedAt: start, duration: 60, id: file.recordingID)
    #expect(saved.id == file.recordingID)
    let sweep = rig.sweep()
    #expect(sweep.attached.isEmpty && sweep.kept.isEmpty, "nothing new to tell")
    #expect(try rig.store.recordings(in: nb) == [saved])
    #expect(!rig.exists(file))

    // Two sweeps that listed the same file (two windows): the second finds it done.
    let other = try rig.leave(nb, at: start + 200)
    let listed = rig.measured()
    #expect(rig.store.recoverRecordings(listed, live: []).attached.map(\.recording.id) == [other.recordingID])
    let late = rig.store.recoverRecordings(listed, live: [])
    #expect(late.attached.isEmpty && late.kept.isEmpty)
    #expect(try rig.store.recordings(in: nb).count == 2)
    // Stop's own retry after a sweep saved the recording: succeeds although the file is gone.
    #expect(try rig.store.saveRecording(notebookID: nb, fileAt: rig.folder.appending(path: other.name), startedAt: start, duration: 60,
                                        title: "Lecture", id: other.recordingID).recording.id == other.recordingID)
    #expect(try rig.store.recordings(in: nb).count == 2)
}

@Test @MainActor func aRecordingTheUserDeletedIsNotBroughtBack() throws {
    let rig = try Rig()
    let nb = try rig.notebook(), file = try rig.leave(nb)
    try rig.store.addRecording(notebookID: nb, fileAt: rig.folder.appending(path: file.name), startedAt: start, duration: 60, id: file.recordingID)
    try rig.store.deleteRecording(file.recordingID, in: nb)
    #expect(rig.sweep().attached.isEmpty)
    #expect(try rig.store.recordings(in: nb).isEmpty)
    #expect(!rig.exists(file))
}

@Test @MainActor func aSavedRecordingWhoseAudioIsMissingGetsItBackFromTheLeftover() throws {
    let rig = try Rig()
    let nb = try rig.notebook(), file = try rig.leave(nb)
    let saved = try rig.store.addRecording(notebookID: nb, fileAt: rig.folder.appending(path: file.name), startedAt: start, duration: 60, id: file.recordingID)
    try FileManager.default.removeItem(at: LibraryStore.assetsURL(rootURL: rig.root, notebookID: nb).appending(path: saved.assetID))
    _ = rig.sweep()
    #expect(rig.store.isDownloaded(saved, in: nb), "the only copy of the audio isn't thrown away")
    #expect(try rig.store.recordings(in: nb) == [saved])
}

@Test @MainActor func recordingsWithoutAHomeStayInTheRecoveryList() throws {
    let rig = try Rig()
    let nb = try rig.notebook("Physics"), purged = try rig.notebook(), target = try rig.notebook("Target")
    let inTrash = try rig.leave(nb), lost = try rig.leave(purged, at: start + 10)
    try rig.store.trashNotebook(nb)
    try rig.store.purgeNotebook(purged)
    var sweep = rig.sweep()
    #expect(sweep.attached.isEmpty)
    #expect(sweep.kept.map(\.found.file) == [inTrash, lost])
    #expect(sweep.kept.map(\.reason) == [.notebookTrashed(title: "Physics"), .notebookGone])
    #expect(rig.exists(inTrash) && rig.exists(lost))
    #expect(try rig.store.recordings(in: nb).isEmpty, "a purge in 30 days would take it along")

    // Restored: the next sweep attaches it.
    try rig.store.restoreNotebook(nb)
    sweep = rig.sweep()
    #expect(sweep.attached.map(\.notebookID) == [nb])
    #expect(sweep.kept.map(\.found.file) == [lost])

    // The other one goes where the user puts it, and leaves the list.
    let added = try rig.store.attachRecording(sweep.kept[0].found, to: target)
    #expect(try rig.store.recordings(in: target) == [added])
    #expect(added.startedAt == sweep.kept[0].found.startedAt)
    #expect(!rig.exists(lost) && rig.sweep().kept.isEmpty)
}

@Test @MainActor func aPurgeBySyncSendsTheLeftoverToTheRecoveredCopy() throws {
    let rig = try Rig()
    let nb = try rig.notebook(), copy = try rig.notebook("Lecture (Recovered)")
    try rig.leave(nb)
    try rig.store.purgeNotebook(nb)
    rig.store.recoveredCopies[nb] = copy
    #expect(rig.sweep().attached.map(\.notebookID) == [copy])
}

@Test @MainActor func damagedAndLiveFilesAreLeftAlone() throws {
    let rig = try Rig()
    let nb = try rig.notebook()
    let cut = try rig.leave(nb), running = try rig.leave(nb, at: start + 5)
    let before = try Data(contentsOf: rig.folder.appending(path: cut.name))
    let sweep = rig.sweep(live: [running.name], duration: nil)
    #expect(sweep.attached.isEmpty)
    #expect(sweep.kept.map(\.found.file) == [cut] && sweep.kept.map(\.reason) == [.damaged])
    #expect(try Data(contentsOf: rig.folder.appending(path: cut.name)) == before)
    #expect(rig.exists(running))
}

@Test @MainActor func aFailedAttachKeepsTheFileAndTheOthersGoOn() throws {
    let rig = try Rig()
    // The same path as a full disk: the write into the notebook throws. Here its assets folder can't be made.
    let full = try rig.notebook("Full"), newer = try rig.notebook("Newer"), fine = try rig.notebook("Fine")
    let assets = LibraryStore.assetsURL(rootURL: rig.root, notebookID: full)
    try FileManager.default.removeItem(at: assets)
    try Data().write(to: assets)
    // Recordings saved by a newer app version are never overwritten.
    let sidecar = LibraryStore.packageURL(rootURL: rig.root, notebookID: newer).appending(path: RecordingState.fileName)
    try Data(#"{"format":2,"items":[]}"#.utf8).write(to: sidecar)
    let one = try rig.leave(full), two = try rig.leave(newer, at: start + 1), three = try rig.leave(fine, at: start + 2)

    let sweep = rig.sweep()
    #expect(sweep.attached.map(\.recording.id) == [three.recordingID])
    #expect(sweep.kept.map(\.found.file) == [one, two])
    for kept in sweep.kept { if case .saveFailed = kept.reason {} else { Issue.record("\(kept.reason)") } }
    #expect(rig.exists(one) && rig.exists(two))

    // Space again: the next sweep saves it.
    try FileManager.default.removeItem(at: assets)
    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: false)
    #expect(rig.sweep().attached.map(\.recording.id) == [one.recordingID])
}

@Test @MainActor func listingIgnoresStrangersEmptyFilesAndAMissingFolder() throws {
    let rig = try Rig()
    let nb = try rig.notebook(), file = try rig.leave(nb)
    try Data("x".utf8).write(to: rig.folder.appending(path: "notes.txt"))
    try Data().write(to: rig.folder.appending(path: RecordingFile(notebookID: nb).name))
    try FileManager.default.createDirectory(at: rig.folder.appending(path: RecordingFile(notebookID: nb).name), withIntermediateDirectories: true)
    #expect(RecordingRecovery.found(in: rig.folder).map(\.file) == [file])
    #expect(RecordingRecovery.found(in: rig.root.appending(path: "nowhere")).isEmpty)
    _ = rig.sweep()
    #expect(FileManager.default.fileExists(atPath: rig.folder.appending(path: "notes.txt").path))
}

@Test func recoveryTextsCountAndExplain() {
    #expect(RecordingRecovery.attachedNotice(1) == "A recording that wasn’t saved last time was added to this notebook.")
    #expect(RecordingRecovery.attachedNotice(2).hasPrefix("2 recordings"))
    #expect(RecordingRecovery.keptNotice(1).contains("Recordings"))
    #expect(RecordingRecovery.Reason.notebookTrashed(title: "Physics").message.contains("“Physics”"))
    #expect(RecordingRecovery.Reason.saveFailed("Disk full.").message.contains("Disk full."))
}

// MARK: THE-21, what keeps recording

@Test func resizingSwappingAndUnsplittingKeepTheRecordingNotebookOnScreen() {
    let a = UUID(), b = UUID(), c = UUID()
    var tabs = TabsModel(tabs: [a, b, c])
    #expect(tabs.onScreen(active: a) == [a])
    #expect(tabs.onScreen(active: nil).isEmpty)

    // Splitting keeps the open document; both panes may record (never at once: there is one microphone).
    tabs.showSplit(SplitLayout(leftID: a, rightID: b))
    #expect(tabs.onScreen(active: b) == [a, b])
    tabs.split?.swap()
    #expect(tabs.onScreen(active: b) == [a, b])

    // Unsplit: the document that takes the window goes on recording, the other left the screen.
    tabs.split = nil
    #expect(tabs.onScreen(active: b) == [b])
    // Another document, or the library.
    tabs.open(c)
    #expect(tabs.onScreen(active: c) == [c])
    #expect(tabs.onScreen(active: nil).isEmpty)
}
