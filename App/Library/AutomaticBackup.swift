import MarginCore
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import BackgroundTasks
#endif

/// Copies the library once a day into a folder the user picks (Files, iCloud Drive, a USB disk): `BackupStore` writes
/// it, `BackupSchedule` says when. It runs while Margin is open, and at night on the charger when iPadOS allows it.
/// Everything here is this device's own setting.
@MainActor @Observable final class AutomaticBackup {
    private(set) var isOn: Bool
    /// The picked folder's name; nil until one is picked.
    private(set) var folderName: String?
    var keep: Int {
        didSet {
            defaults.set(keep, forKey: "MarginBackupKeep")
            if keep < oldValue { pruneNow() }
        }
    }
    /// The Restore sheet is open, or still restoring: nothing new is written, and nothing it could read is deleted.
    @ObservationIgnored var isRestoring = false { didSet { if oldValue, !isRestoring { runIfDue() } } }
    private(set) var status: BackupStatus
    private(set) var progress: (done: Int, total: Int)?

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let defaults = Prefs.store
    private var task: Task<Void, Never>?
    @ObservationIgnored private var runID = 0

    init(library: LibraryStore) {
        self.library = library
        let defaults = Prefs.store
        isOn = defaults.bool(forKey: "MarginBackupOn")
        folderName = defaults.string(forKey: "MarginBackupFolderName")
        keep = defaults.object(forKey: "MarginBackupKeep") as? Int ?? BackupSchedule.defaultKeep
        status = defaults.data(forKey: "MarginBackupStatus").flatMap { try? JSONDecoder().decode(BackupStatus.self, from: $0) } ?? BackupStatus()
    }

    var running: Bool { task != nil }

    /// Keeps access to `url` across launches and makes a backup there. `daily`: also turns the automatic ones on, which
    /// makes the first. False for "Back Up Now", which is asked for once and changes no setting but the folder.
    func use(_ url: URL, daily: Bool = true) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            defaults.set(try url.bookmarkData(), forKey: "MarginBackupFolder")
        } catch {
            change { $0.failure = "This folder can’t be used for backups. \(error.localizedDescription)" }
            return
        }
        folderName = url.lastPathComponent
        defaults.set(folderName, forKey: "MarginBackupFolderName")
        cancel()   // one that still writes into the folder used before
        status = BackupStatus()
        if daily { setOn(true) } else { change { $0.startedAt = isOn ? .now : nil }; run() }
    }

    #if DEBUG
    func useTestFolder(daily: Bool = true) {
        let folder = library.rootURL.appending(path: "Picked Backups", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        use(folder, daily: daily)
    }
    #endif

    func setOn(_ on: Bool) {
        isOn = on
        defaults.set(on, forKey: "MarginBackupOn")
        change { $0.startedAt = on ? $0.startedAt ?? .now : nil }
        if on { runIfDue() } else { cancel() }
    }

    func cancel() { task?.cancel(); task = nil; progress = nil; runID += 1 }

    /// The app came to the front, or iPadOS gave it time in the background.
    @discardableResult func runIfDue() -> Task<Void, Never>? {
        guard isOn, !isRestoring, BackupSchedule.isDue(status) else { return task }
        return run(always: false)
    }

    /// `always`: "Back Up Now" copies an unchanged library too.
    @discardableResult func run(always: Bool = true) -> Task<Void, Never>? {
        guard task == nil, !isRestoring else { return task }
        let device = deviceID
        runID += 1
        let mine = runID
        let new = Task(priority: .utility) {
            defer { if runID == mine { task = nil; progress = nil } }   // not after a cancel and a new run
            change { $0.triedAt = .now }
            do {
                let stamp = BackupSchedule.stamp(of: library)
                try await withFolder { folder in
                    let unchanged = await Task.detached { [made = status.madeAt] in
                        BackupStore.list(in: folder).contains { $0.date == made }
                    }.value && status.stamp == stamp && status.problems.isEmpty   // what was missing may be readable now
                    if unchanged && !always { change { $0.checkedAt = .now; $0.failure = nil }; return }
                    let entry = try await BackupStore.make(from: library, at: folder, device: device) { done, total in
                        Task { @MainActor [weak self] in if self?.running == true { self?.progress = (done, total) } }
                    }
                    try Task.checkCancellation()
                    change {
                        $0.madeAt = entry.date; $0.checkedAt = entry.date; $0.documents = entry.documents
                        $0.problems = entry.problems; $0.stamp = stamp; $0.failure = nil
                    }
                    if !isRestoring { await BackupStore.prune(in: folder, device: device, keep: keep, made: entry.folderName) }
                }
            } catch is CancellationError {
            } catch BackupStore.BackupError.noDocuments {   // nothing to lose yet
                change { $0.checkedAt = .now; $0.failure = nil }
            } catch CocoaError.fileWriteOutOfSpace {
                if runID == mine { change { $0.failure = "There isn’t enough space in the backup folder. Keep fewer backups, free some space or choose another folder." } }
            } catch { if runID == mine { change { $0.failure = error.localizedDescription } } }
        }
        task = new
        return new
    }

    /// Fewer are to be kept: makes room at once, also when the disk is too full for the next backup.
    private func pruneNow() {
        guard task == nil, !isRestoring, folderName != nil else { return }   // a running backup prunes at its end
        let device = deviceID, keep = keep
        Task(priority: .utility) {
            try? await withFolder { await BackupStore.prune(in: $0, device: device, keep: keep, made: "") }
            if status.failure != nil { change { $0.triedAt = nil }; runIfDue() }
        }
    }

    /// The picked folder with access to it, for as long as `body` runs. Finding it can wait for a disk: not on the main actor.
    func withFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
        guard let data = defaults.data(forKey: "MarginBackupFolder") else { throw Problem.unreachable }
        let found = await Task.detached { () -> (URL, stale: Bool)? in
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
            return (url, stale)
        }.value
        // A bookmark follows a deleted folder into the Trash.
        guard let (url, stale) = found, !BackupStore.isInTrash(url) else { throw Problem.unreachable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard await Task.detached(operation: { (try? url.checkResourceIsReachable()) == true }).value else { throw Problem.unreachable }
        if stale, defaults.data(forKey: "MarginBackupFolder") == data, let fresh = try? url.bookmarkData() { defaults.set(fresh, forKey: "MarginBackupFolder") }
        return try await body(url)
    }

    enum Problem: LocalizedError {
        case unreachable
        var errorDescription: String? { "The backup folder can’t be reached. Connect its disk, or choose another folder." }
    }

    /// The library itself couldn't be opened: nothing was backed up today.
    func failed(_ error: Error) { change { $0.triedAt = .now; $0.failure = error.localizedDescription } }

    private func change(_ edit: (inout BackupStatus) -> Void) {
        edit(&status)
        if let data = try? JSONEncoder().encode(status) { defaults.set(data, forKey: "MarginBackupStatus") }
    }

    /// Tells this device's backups from another's in a shared folder. On iPad not a stored id: an iPad set up from
    /// another one's device backup would have the same.
    private var deviceID: String {
        #if os(iOS)
        if let id = UIDevice.current.identifierForVendor { return id.uuidString }
        #endif
        if let id = defaults.string(forKey: "MarginBackupDevice") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "MarginBackupDevice")
        return id
    }

    // MARK: In the background

    #if os(iOS)
    nonisolated static let taskID = "com.nairsh.margin.backup"

    /// Before the app has finished launching (`MarginApp.init`), as iPadOS asks.
    static func register(_ shared: SharedLibrary) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: .main) { task in
            nonisolated(unsafe) let task = task   // on the main queue, here and below
            MainActor.assumeIsolated {
                let finish = Finish { success in
                    shared.backup.scheduleNext()
                    task.setTaskCompleted(success: success)
                }
                // At once: a big file being copied doesn't stop in time. What is half made is hidden and cleared next time.
                task.expirationHandler = { @Sendable in Task { @MainActor in shared.backup.cancel(); finish(false) } }
                Task {
                    do {
                        try shared.load()   // iPadOS may have started the app just for this
                        await shared.backup.runIfDue()?.value
                    } catch { shared.backup.failed(error) }
                    finish(shared.backup.status.failure == nil)
                }
            }
        }
    }

    /// A background task may be completed only once: when it is done, or when its time is up.
    @MainActor private final class Finish {
        private var act: ((Bool) -> Void)?
        init(_ act: @escaping (Bool) -> Void) { self.act = act }
        func callAsFunction(_ success: Bool) { act?(success); act = nil }
    }

    /// Asks for time tonight, on the charger. iPadOS decides; the next launch catches up.
    func scheduleNext() {
        guard isOn else { return }
        let request = BGProcessingTaskRequest(identifier: Self.taskID)
        request.requiresExternalPower = true
        request.earliestBeginDate = Calendar.current.nextDate(after: .now, matching: DateComponents(hour: 1), matchingPolicy: .nextTime)
        try? BGTaskScheduler.shared.submit(request)
    }
    #endif
}

/// The Settings section (Figma S1 `137:44376`, "Automatic backup").
struct BackupSettings: View {
    let shared: SharedLibrary
    @Bindable var backup: AutomaticBackup
    @State private var choosing = false
    /// Whether the folder being chosen is for daily backups, or for "Back Up Now".
    @State private var choosesDaily = true
    @State private var restoring: BackupSheetModel?

    var body: some View {
        MSettingsGroup(title: "Automatic backup", footer: "Copies every document once a day into a folder you choose: on this device, in iCloud Drive or on a USB disk. It runs while Margin is open, or at night while charging. Recently Deleted and page history aren’t included.\n\nA backup is a folder with one editable Margin file for each document, so it needs about as much space as your notes.") {
            MSettingsRow(title: "Back up automatically", accessoryReadsTitle: true) {
                Toggle("Back up automatically", isOn: Binding(get: { backup.isOn }, set: { on in
                    if on, backup.folderName == nil { choose() } else { backup.setOn(on) }
                })).labelsHidden().toggleStyle(.marginSwitch).accessibilityIdentifier("backupToggle")
            }
            // Another folder for single backups doesn't turn the daily ones on.
            Button { choose(daily: backup.isOn || backup.folderName == nil) } label: { MSettingsRow(title: "Location", value: backup.folderName ?? "Choose…", chevron: true) }
                .buttonStyle(.plain).accessibilityIdentifier("backupLocation")
            MMenu {
                ForEach(BackupSchedule.keepChoices, id: \.self) { count in
                    MMenuChoice(title: "Last \(count) backups", chosen: count == backup.keep) { backup.keep = count }
                }
            } label: { MSettingsRow(title: "Keep", value: "Last \(backup.keep) backups", chevron: true) }
                .buttonStyle(.plain).disabled(!keeps).opacity(keeps ? 1 : 0.45).accessibilityIdentifier("backupKeep")
            MSettingsRow(title: "Last backup", value: lastBackup)
                .accessibilityElement(children: .ignore).accessibilityLabel("Last backup").accessibilityValue(lastBackup)
                .accessibilityIdentifier("backupLast")
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").mText(.caption).foregroundStyle(DS.token.accentRed)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("backupProblem")
            }
        }
        HStack(spacing: 12) {
            // Without a folder it asks for one first.
            Button(backup.running ? "Backing Up…" : backup.folderName == nil ? "Back Up Now…" : "Back Up Now") {
                if backup.folderName == nil { choose(daily: false) } else { backup.run() }
            }
            .buttonStyle(.mSecondary).disabled(backup.running)
            .accessibilityIdentifier("backUpNow")
            Button("Restore from Backup…") { restoring = BackupSheetModel(shared: shared) }
                .buttonStyle(.mSecondary)
                .accessibilityIdentifier("settingsRestoreBackup")
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { backup.use(url, daily: choosesDaily) }
        }
        .sheet(item: $restoring) { model in RestoreBackupSheet(library: model) { restoring = nil }.windowSheet() }
    }

    /// "Back Up Now" deletes old backups too, so the number matters from the first folder on.
    private var keeps: Bool { backup.isOn || backup.folderName != nil }

    private func choose(daily: Bool = true) {
        #if DEBUG
        if TestHooks.current.backupFolder { backup.useTestFolder(daily: daily); return }
        #endif
        choosesDaily = daily
        choosing = true
    }

    private var lastBackup: String {
        if let progress = backup.progress { return "\(progress.done) of \(progress.total) documents…" }
        guard let made = backup.status.madeAt else { return "Never" }
        return "\(SyncCopyTable.backupDate(made)) · \(backup.status.documents == 1 ? "1 document" : "\(backup.status.documents) documents")"
    }

    /// Why the last try failed, or what the last backup lacks.
    private var problem: String? {
        if let failure = backup.status.failure { return "The last backup didn’t work. \(failure)" }
        let missing = backup.status.problems
        guard !missing.isEmpty else { return nil }
        return (missing.prefix(3) + (missing.count > 3 ? ["And \(missing.count - 3) more."] : [])).joined(separator: "\n")
    }
}
