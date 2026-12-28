import CloudKit
import MarginCloud
import MarginCore
import SwiftUI

@MainActor @Observable
final class SharedLibrary {
    /// Runs from the start of the app's own code until the first screen with the loaded library (docs/benchmarks.md).
    @ObservationIgnored let launch = Signposts.begin("launch.library")
    let library: LibraryStore
    /// Saves and retries for every notebook with unsaved changes, whether or not a tab still shows it.
    let savers: DocumentSavers
    let toolOptions: ToolOptionsStore
    let search = SearchController()
    let presentation = PresentationState()
    /// The user's own papers.
    @ObservationIgnored private(set) lazy var templates = PaperTemplates(rootURL: library.rootURL)
    let backup: AutomaticBackup
    private(set) var sync: SyncCoordinator?
    private(set) var isLoaded = false
    private struct WeakEditor { weak var value: EditorState? }
    private var editors: [UUID: WeakEditor] = [:]
    private var openEditors: [EditorState] { editors.values.compactMap(\.value) }
    /// Every window's session. A notebook is on screen in one window only, since all windows share its editor.
    private let sessions = NSHashTable<AppSession>.weakObjects()
    private(set) var demoID: UUID?
    /// Purged notebook -> the copy sync made of work its purger never saw: an editor showing it switches there.
    private(set) var recoveredCopies: [UUID: UUID] = [:]
    /// Bumped when cards change (here or by sync), so notebook tiles recount what's due.
    var studyRevision = 0 { didSet { refreshDue() } }
    /// Due cards per notebook for the library tiles; notebooks with nothing due are absent.
    private(set) var dueCounts: [UUID: Int] = [:]
    private var dueCount: Task<Void, Never>?
    /// UI-test and screenshot overrides (DEBUG only): the unsigned build has no CloudKit engine to report a status
    /// or a backup location. Never set in a user's library.
    #if DEBUG
    @ObservationIgnored var syncOverride: SyncStatus?
    var backupLocationOverride: URL?
    #endif

    init() {
        var root = URL.applicationSupportDirectory.appending(path: "Margin", directoryHint: .isDirectory)
        #if DEBUG
        if let test = Self.testLibraryRoot() { root = test }
        #endif
        let library = LibraryStore(rootURL: root)
        self.library = library
        savers = DocumentSavers(library: library)
        toolOptions = ToolOptionsStore()   // after `testLibraryRoot`, which empties the test settings

        backup = AutomaticBackup(library: library)
        savers.didSave = { [weak self] in self?.sync?.schedule() }
        #if os(iOS)
        ExternalDisplaySceneDelegate.presentation = presentation
        // The Mac asks first (`MarginAppDelegate`); iOS only tells. No queue: the save runs inside the notification,
        // and the app ends when that returns. Nothing can be shown any more, so an error is only logged.
        _ = NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                do { try self?.saveBeforeTermination() } catch { print("[margin] save at termination failed: \(error)") }
            }
        }
        #endif
    }

    func load() throws {
        guard !isLoaded else { return }
        defer { if !isLoaded { launch?.cancel() } }
        #if DEBUG
        try ScreenshotFixture.seed(root: library.rootURL)
        try DamageFixture.damage(root: library.rootURL)
        #endif
        try library.load()
        isLoaded = true
        // N14: notebooks in Recently Deleted for 30 days are deleted for good. Never blocks opening the library.
        do { try library.purgeExpiredTrash() } catch { print("[margin] trash purge failed: \(error)") }
        #if DEBUG
        demoID = try seedDemo()
        #endif
        search.refresh(library, immediately: true)
        #if DEBUG
        if let id = demoID { AIFixture.seedHandwriting(search: search, library: library, notebookID: id) }
        #endif
        refreshDue()
        Task { await RecordingRecoveryModel.shared.sweep(library) }   // recordings a crash or a failed save left behind
        // Signing setup supplies this identifier alongside the CloudKit entitlement.
        // Never instantiate CKContainer in the unsigned app (it can terminate the process).
        if TestHooks.current.screenshotState == nil,
           let identifier = Bundle.main.object(forInfoDictionaryKey: "MarginCloudContainerIdentifier") as? String,
           !identifier.isEmpty, FileManager.default.ubiquityIdentityToken != nil {
            let coordinator = SyncCoordinator(store: library) {
                CloudKitEngine(container: CKContainer(identifier: identifier), state: $0, coordinator: $1)
            }
            coordinator.onIncoming = { [weak self] result in self?.handleIncoming(result) }
            sync = coordinator
            coordinator.start()
        }
        #if DEBUG
        try RecoveredNoticeFixture.seed(shared: self)
        try SyncStatesFixture.seed(shared: self)
        #endif
    }

    /// What a batch of merged records means for the open windows. Sync calls it; so does a DEBUG fixture
    /// (`RecoveredNoticeFixture`), since the unsigned build has no iCloud container to sync with.
    func handleIncoming(_ result: IncomingResult) {
        recoveredCopies.merge(result.recovered) { _, b in b }
        noteRecovered(result.recovered)
        for (id, weakEditor) in editors where result.changedPages[id] != nil || result.trashNotices[id] != nil {
            weakEditor.value?.didApplySyncMerge(trashNotices: result.trashNotices[id] ?? [])
        }
        // Recordings and cards merge into audio.json and study.json, which changedPages doesn't cover.
        for editor in openEditors { editor.audio.reload() }
        studyRevision += 1
        search.refresh(library, immediately: true)
    }

    /// Recovered copies the library hasn't explained yet, oldest first. Notebooks that arrive from other devices
    /// (`materialized`) get no notice: they just appear in the library.
    private(set) var recoveryNotices: [RecoveryNotice] = []

    /// Notices whose copy is still a live notebook, with its current title (it may have been renamed or deleted since).
    var visibleRecoveryNotices: [RecoveryNotice] {
        guard !recoveryNotices.isEmpty else { return [] }
        let titles = liveTitles()
        return recoveryNotices.compactMap { notice in
            titles[notice.copyID].map { RecoveryNotice(id: notice.id, copyID: notice.copyID, copyTitle: $0) }
        }
    }

    func dismissRecovery(_ id: UUID) { recoveryNotices.removeAll { $0.id == id } }
    func dismissRecoveryNotices() { recoveryNotices = [] }

    private func liveTitles() -> [UUID: String] {
        Dictionary(library.notebooks.map { ($0.id, $0.title) }, uniquingKeysWith: { $1 })
    }

    private func noteRecovered(_ recovered: [UUID: UUID]) {
        guard !recovered.isEmpty else { return }
        let titles = liveTitles()
        for (id, copyID) in recovered.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            guard let copyTitle = titles[copyID] else { continue }
            recoveryNotices.removeAll { $0.id == id }
            recoveryNotices.append(RecoveryNotice(id: id, copyID: copyID, copyTitle: copyTitle))
        }
        let visible = visibleRecoveryNotices
        if !visible.isEmpty { AccessibilityNotification.Announcement(RecoveryNotice.message(visible)).post() }
    }

    /// Changes when open search results have to be looked up again: a notebook was saved, added or deleted (titles,
    /// page numbers), or the index has new words.
    var searchState: String { "\(library.contentVersion)-\(search.revision)" }

    /// Recounts due cards off the main thread. Also called when the app becomes active, since cards fall due as time passes.
    func refreshDue() {
        dueCount?.cancel()   // a launch asks several times in a row; only the last count is shown
        let root = library.rootURL, ids = library.notebooks.map(\.id)
        dueCount = Task.detached(priority: .utility) {
            let counts = LibraryStore.dueCounts(rootURL: root, notebookIDs: ids)
            await MainActor.run { [weak self] in
                guard !Task.isCancelled, let self, self.dueCounts != counts else { return }
                self.dueCounts = counts
            }
        }
    }

    /// Settings' "Draw with finger": saved, and applied to every open notebook.
    func setDrawWithFinger(_ on: Bool) {
        toolOptions.drawWithFinger = on
    }

    /// AI turned off: no open notebook (other tabs and windows too) keeps an Ask AI panel to reopen later.
    func closeAskAI() {
        for editor in openEditors { editor.askAI = nil; editor.askAILast = nil }
    }

    func editor(for id: UUID) throws -> EditorState {
        if let editor = editors[id]?.value { return editor }
        let document = try library.openNotebook(id)
        let editor = EditorState(document: document, library: library, saver: savers.saver(for: document), toolOptions: toolOptions)
        #if DEBUG
        if TransfersFixture.enabled { Task { await TransfersFixture.seedSkippedTitle(editor: editor, library: library) } }
        #endif
        editors[id] = WeakEditor(value: editor)
        return editor
    }

    func register(_ session: AppSession) { sessions.add(session) }
    /// The Mac's Settings window has no library of its own to show the tour in.
    #if os(macOS)
    /// Asked for in Settings while no notebook window was open: the next one shows it.
    @ObservationIgnored var tourIsWanted = false
    /// The tour, in an open window that comes forward. False without one.
    func openTour() -> Bool {
        guard let session = sessions.allObjects.first(where: { $0.window.isOpen }) else { return false }
        session.window.comeForward {}
        session.openTour()
        return true
    }
    #endif
    /// The other open window that has this notebook on screen.
    func window(showing id: UUID, besides session: AppSession) -> AppSession? {
        sessions.allObjects.first { $0 !== session && $0.window.isOpen && $0.pane(showing: id) != nil }
    }
    func windowWithEditor(besides session: AppSession) -> AppSession? {
        sessions.allObjects.first { $0 !== session && $0.window.isOpen && $0.editor != nil }
    }

    /// Every open notebook, in all windows, keeps only its pages on screen and its unsaved ones.
    func trimMemory() {
        for editor in openEditors { editor.trimMemory(keepVisible: true) }
    }
    #if DEBUG
    /// For the UI tests' `liveEditorCount`.
    var liveEditorCount: Int { openEditors.count }
    /// Why each one is still there: what it holds (`EditorHolds`), or 0 when only the interface or a task keeps it.
    var liveEditorHolds: String {
        openEditors.map { "\($0.document.notebook.title): \($0.holds.rawValue)" }.sorted().joined(separator: ", ")
    }
    #endif

    /// Export from a library window must also include a text draft in another
    /// window displaying this notebook. Editors are shared across those windows.
    func exportSource(_ id: UUID) async throws -> ExportSource {
        if let editor = editors[id]?.value, !editor.commitText() {
            throw AppError.textNotSaved(reason: editor.errorMessage)
        }
        return try await library.savedExportSource(id)
    }

    /// Termination is an explicit boundary: finish drafts and synchronously flush every document, including one
    /// whose window has just closed. One that fails doesn't stop the others; the first error is thrown.
    func saveBeforeTermination() throws {
        toolOptions.flushOptionsSave()
        let open = openEditors
        try library.saveBeforeTermination(
            drafts: open.map { editor in
                { guard editor.commitText() else { throw AppError.textNotSaved(reason: editor.errorMessage) } }
            },
            recordings: open.map { editor in
                { guard editor.audio.stopRecording() else { throw AppError.recordingNotSaved(reason: editor.errorMessage ?? "") } }
            })
        sync?.schedule()
    }
}
