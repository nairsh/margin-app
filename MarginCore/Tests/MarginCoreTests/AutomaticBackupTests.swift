import Foundation
import Synchronization
import Testing
@testable import MarginCore

private var fm: FileManager { .default }

@MainActor private struct Fixture {
    let root = fm.temporaryDirectory.appending(path: "AutomaticBackupTests-\(UUID())", directoryHint: .isDirectory)
    let store: LibraryStore
    var backups: URL { root.appending(path: "Picked", directoryHint: .isDirectory) }

    init(titles: [String] = ["A", "B", "C"]) throws {
        store = try freshStore(root.appending(path: "Library", directoryHint: .isDirectory))
        for title in titles { _ = try store.createNotebook(title: title, coverColor: .black) }
    }
    func id(_ title: String) -> UUID { store.notebooks.first { $0.title == title }!.id }
    func names() -> [String] { ((try? fm.contentsOfDirectory(atPath: backups.path)) ?? []).sorted() }
    func cleanUp() { try? fm.removeItem(at: root) }
}

@Test @MainActor func aDamagedDocumentDoesntStopTheBackup() async throws {
    let f = try Fixture()
    defer { f.cleanUp() }
    let packages = f.store.rootURL
    try Data("{".utf8).write(to: Layout.notebookFile(Layout.package(packages, f.id("A"))))
    let b = try f.store.openNotebook(f.id("B")).notebook.pages[0].id
    try Data("not a page".utf8).write(to: Layout.pageFile(Layout.package(packages, f.id("B")), b))

    let entry = try await BackupStore.make(from: f.store, at: f.backups, device: "me")
    #expect(entry.documents == 2 && entry.problems.count == 2)
    #expect(entry.problems.contains { $0.contains("“A”") } && entry.problems.contains { $0.contains("“B”") && $0.contains("blank: 1") })
    #expect(f.names() == [entry.folderName], "nothing hidden left")
    let restored = try await BackupStore.restore(entry, from: f.backups, into: f.store)
    #expect(restored.restored == 2 && restored.failed.isEmpty)
}

@Test @MainActor func aCancelledOrFailedBackupLeavesOlderOnesAndNothingElse() async throws {
    let f = try Fixture()
    defer { f.cleanUp() }
    let first = try await BackupStore.make(from: f.store, at: f.backups, device: "me")

    let cancelled = await Task {
        try await BackupStore.make(from: f.store, at: f.backups, device: "me") { done, _ in
            if done == 2 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }.result
    #expect(throws: CancellationError.self) { try cancelled.get() }
    #expect(f.names() == [first.folderName])

    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.backups.path)
    await #expect(throws: CocoaError.self) { try await BackupStore.make(from: f.store, at: f.backups, device: "me") }
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.backups.path)
    #expect(f.names() == [first.folderName] && BackupStore.list(in: f.backups).map(\.id) == [first.id])
    #expect(f.store.notebooks.count == 3)
}

@Test @MainActor func leftoversOfThisDeviceAreClearedAndPruningKeepsWhatIsNotItsOwn() async throws {
    let f = try Fixture(titles: ["A"])
    defer { f.cleanUp() }
    for name in [".margin-backup-me-1", ".margin-backup-third-1", "Photos"] {
        try fm.createDirectory(at: f.backups.appending(path: name), withIntermediateDirectories: true)
    }
    func make(day: Int, device: String?) async throws -> String {
        try await BackupStore.make(from: f.store, at: f.backups, now: Date(timeIntervalSince1970: 1_797_000_000 + Double(day) * 86_400), device: device).folderName
    }
    let byHand = try await make(day: 0, device: nil), other = try await make(day: 1, device: "other")
    var own: [String] = []
    for day in 2...5 { own.append(try await make(day: day, device: "me")) }
    #expect(!f.names().contains(".margin-backup-me-1") && f.names().contains(".margin-backup-third-1"))

    try fm.moveItem(at: f.backups.appending(path: own[0]), to: f.backups.appending(path: "Before the exam"))
    await BackupStore.prune(in: f.backups, device: "me", keep: 2, made: own[3])
    #expect(Set(f.names()) == [byHand, other, own[2], own[3], "Before the exam", ".margin-backup-third-1", "Photos"])
    // The clock was ahead before: the one just made has the oldest date and still stays.
    await BackupStore.prune(in: f.backups, device: "me", keep: 0, made: own[2])
    #expect(f.names().contains(own[2]) && f.names().contains(own[3]))
}

@Test @MainActor func theLastCompleteBackupStaysWhileNewerOnesLackSomething() async throws {
    let f = try Fixture()
    defer { f.cleanUp() }
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let complete = try await BackupStore.make(from: f.store, at: f.backups, now: start, device: "me")
    try Data("{".utf8).write(to: Layout.notebookFile(Layout.package(f.store.rootURL, f.id("A"))))
    // Even when the library was rebuilt since and no longer lists the damaged document.
    try? fm.removeItem(at: f.store.rootURL.appending(path: "index.bin"))
    let store = try freshStore(f.store.rootURL)
    #expect(store.notebooks.count == 2)
    var newest = complete
    for day in 1...3 {
        newest = try await BackupStore.make(from: store, at: f.backups, now: start + Double(day) * 86_400, device: "me")
        #expect(newest.documents == 2 && !newest.problems.isEmpty)
        await BackupStore.prune(in: f.backups, device: "me", keep: 1, made: newest.folderName)
    }
    #expect(Set(f.names()) == [complete.folderName, newest.folderName])
    #expect(BackupStore.list(in: f.backups).map { $0.problems.isEmpty } == [false, true], "the list says which is incomplete")
}

@Test @MainActor func aFileThatIsNotOnThisDeviceIsNamed() async throws {
    let f = try Fixture(titles: ["A"])
    defer { f.cleanUp() }
    let doc = try f.store.openNotebook(f.id("A"))
    let image = try doc.addAsset(Data("photo".utf8), kind: .image)
    try doc.apply(.add([.image(ImageElement(frame: CGRect(x: 0, y: 0, width: 10, height: 10), assetID: image.id))]), to: doc.notebook.pages[0].id)
    try doc.save()
    #expect(try await BackupStore.make(from: f.store, at: f.backups).problems.isEmpty)
    try fm.removeItem(at: doc.assetURL(image.id))
    let lacking = try await BackupStore.make(from: f.store, at: f.backups)
    #expect(lacking.documents == 1 && lacking.problems.count == 1 && lacking.problems[0].contains("“A”"))
}

@Test func aBackupIsDueOnceADayAndRetriedAfterAnHour() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    let noon = Date(timeIntervalSince1970: 1_797_000_000 - 1_797_000_000.truncatingRemainder(dividingBy: 86_400) + 43_200)
    func due(_ change: (inout BackupStatus) -> Void) -> Bool {
        var status = BackupStatus()
        change(&status)
        return BackupSchedule.isDue(status, now: noon, calendar: calendar)
    }
    #expect(due { _ in }, "never made")
    #expect(!due { $0.checkedAt = noon - 3600 }, "today already")
    #expect(due { $0.checkedAt = noon - 13 * 3600 }, "yesterday evening")
    #expect(due { $0.checkedAt = noon + 3600 }, "the clock was wrong then")
    #expect(!due { $0.failure = "x"; $0.triedAt = noon - 600 })
    #expect(due { $0.failure = "x"; $0.triedAt = noon - 3700 })

    var status = BackupStatus()
    #expect(!BackupSchedule.isOverdue(status, now: noon), "never turned on")
    status.startedAt = noon - 8 * 86_400
    #expect(BackupSchedule.isOverdue(status, now: noon), "cut off every time counts too")
    status.checkedAt = noon - 2 * 86_400
    #expect(!BackupSchedule.isOverdue(status, now: noon))
}

@Test @MainActor func theStampChangesWithWhatABackupHolds() throws {
    let f = try Fixture(titles: ["A"])
    defer { f.cleanUp() }
    var seen = [BackupSchedule.stamp(of: f.store)]
    #expect(BackupSchedule.stamp(of: f.store) == seen[0])
    func changed(_ what: Comment, _ change: () throws -> Void) rethrows {
        try change()
        let now = BackupSchedule.stamp(of: f.store)
        #expect(!seen.contains(now), what)
        seen.append(now)
    }
    let id = f.id("A")
    try changed("ink") {
        let doc = try f.store.openNotebook(id)
        try doc.apply(.add([.stroke(Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 1, y: 1)]))]), to: doc.notebook.pages[0].id)
        try doc.save()
    }
    try changed("folder") { _ = try f.store.createFolder(name: "School") }
    try changed("folder colour") { try f.store.setFolderAppearance(f.store.folders[0].id, color: .inkRed, symbol: nil) }
    try changed("flashcards") { try Data("[]".utf8).write(to: Layout.package(f.store.rootURL, id).appending(path: CardState.fileName)) }
    try changed("new document") { _ = try f.store.createNotebook(title: "B", coverColor: .black) }
}

@Test func aFolderInATrashIsNoPlaceForBackups() {
    #expect(BackupStore.isInTrash(URL(filePath: "/var/mobile/Containers/Shared/AppGroup/x/File Provider Storage/.Trash/Backups")))
    #expect(BackupStore.isInTrash(URL(filePath: "/Volumes/USB/.Trashes/501/Backups")))
    #expect(!BackupStore.isInTrash(URL(filePath: "/Volumes/USB/Trash/Backups")))
}

@Test @MainActor func restoringNamesFilesThatTheBackupLost() async throws {
    let f = try Fixture(titles: ["A"])
    defer { f.cleanUp() }
    let doc = try f.store.openNotebook(f.id("A"))
    let image = try doc.addAsset(Data("photo".utf8), kind: .image)
    try doc.apply(.add([.image(ImageElement(frame: CGRect(x: 0, y: 0, width: 10, height: 10), assetID: image.id))]), to: doc.notebook.pages[0].id)
    try doc.save()
    let entry = try await BackupStore.make(from: f.store, at: f.backups)
    try fm.removeItem(at: f.backups.appending(path: "\(entry.folderName)/A.marginexport/assets/\(image.id)"))
    let result = try await BackupStore.restore(entry, from: f.backups, into: f.store)
    #expect(result.restored == 1 && result.warnings.contains { $0.contains("1 file is missing") })
}

/// Saves that replace the page file while others read it: a reader never gets fewer strokes than were saved before.
@Test @MainActor func aPageReadDuringASaveKeepsItsNewestStrokes() async throws {
    let f = try Fixture(titles: ["A"])
    defer { f.cleanUp() }
    let doc = try f.store.openNotebook(f.id("A")), page = doc.notebook.pages[0].id
    func stroke() -> CanvasElement { .stroke(Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 1, y: 1), StrokePoint(x: 9, y: 9)])) }
    try doc.apply(.add((0..<200).map { _ in stroke() }), to: page)
    try doc.save()
    let url = Layout.pageFile(doc.packageURL, page)
    let done = Mutex(false)
    let reader = Task.detached { () -> Bool in
        var most = 0, ok = true
        while !done.withLock({ $0 }) {
            guard let count = try? NotebookDocument.readContent(at: url, pageID: page).elements.count else { ok = false; break }
            if count < most { ok = false }
            most = max(most, count)
        }
        return ok
    }
    for _ in 0..<150 {
        try doc.apply(.add([stroke()]), to: page)
        try doc.save()
        await Task.yield()
    }
    done.withLock { $0 = true }
    #expect(await reader.value)
}
