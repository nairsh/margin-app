import Foundation

/// Saves one open notebook at the times `AutosavePolicy` picks: after a pause, at least about every 10 s of
/// writing, and again after a failure. Get it from `DocumentSavers`, which gives every window the same one.
///
/// It doesn't need an editor. While something is unsaved its timer holds it, and it holds the document, so a tab
/// closed while the disk was full keeps being retried until it is saved or the notebook is deleted for good.
/// Then nothing holds it and both go away.
@MainActor
public final class DocumentSaver {
    public let document: NotebookDocument
    /// The latest failure. nil after a save.
    public private(set) var lastError: String?

    private var report: (@MainActor (String) -> Bool)?
    private var policy = AutosavePolicy()
    private var timer: Task<Void, Never>?
    /// The save running now; its value: did it succeed.
    private var saving: Task<Bool, Never>?
    /// An edit was made that `didSave` hasn't been called for. The document may save itself, past this saver.
    private var unannounced = false
    private let didSave: @MainActor () -> Void
    private let now: @MainActor () -> AutosavePolicy.Instant
    private let sleep: @MainActor (AutosavePolicy.Instant) async throws -> Void

    /// `sleep`: until a time; throws when cancelled.
    init(document: NotebookDocument, didSave: @escaping @MainActor () -> Void,
         now: @escaping @MainActor () -> AutosavePolicy.Instant,
         sleep: @escaping @MainActor (AutosavePolicy.Instant) async throws -> Void) {
        self.document = document
        self.didSave = didSave
        self.now = now
        self.sleep = sleep
    }

    /// `report` tells the user about a failed save, and returns false if it no longer can (the editor is gone). It
    /// gets each cause once until a save succeeds. An editor that opens while saves are failing hears it at once,
    /// whatever an earlier editor was told.
    public func connect(report: @escaping @MainActor (String) -> Bool) {
        self.report = report
        if policy.listenerChanged(), document.hasUnsavedChanges { tell() }
    }

    private func tell() {
        if let lastError, report?(lastError) == true { policy.userTold() }
    }

    /// A stroke is being drawn. Its ink reaches the document in one piece at pen-up, so no save can hold half of it.
    public var isGestureActive: Bool { policy.isGestureActive }
    /// A save is running, a stroke is being drawn, or an edit is still to be announced.
    var isBusy: Bool { saving != nil || unannounced || isGestureActive }

    /// Call after every change to the document.
    public func edited() {
        unannounced = true
        policy.edited(at: now())
        schedule()
    }

    /// Pen down (true) and pen up (false). Autosaves wait for pen-up, up to `maxDelayDuringGesture`.
    public func gestureActivity(_ active: Bool) {
        if active { policy.gestureBegan() } else { policy.gestureEnded(at: now()) }
        schedule()
    }

    /// Saves now, without waiting for the pause, the retry delay or pen-up. True when the document has nothing
    /// unsaved left, including edits made while it was writing.
    ///
    /// Queued versions and undo steps are written too, but get one try: failing history doesn't throw, so trying
    /// until they are written might never end. They stay queued for the next save.
    @discardableResult
    public func save() async -> Bool {
        var tried = false
        while true {
            if let saving {
                // It clears `hasUnsavedChanges` before it has written the library index: wait for all of it. It may
                // not hold a version queued since it started, so it doesn't count as the try.
                guard await saving.value else { return false }
            } else if document.hasUnsavedChanges || (document.isUnwritten && !tried) {
                tried = true
                guard await start().value else { return false }
            } else {
                break
            }
        }
        if unannounced { unannounced = false; didSave() }
        return true
    }

    private func schedule() {
        timer?.cancel()
        timer = nil
        guard !document.isDeleted, let due = policy.nextSave else { return }
        // Overdue at pen-up: start now, so the next stroke can't put it off again.
        guard due > now() else { start(); return }
        // Strong self on purpose: see the type's comment.
        timer = Task {
            do { try await self.sleep(due) } catch { return }
            // Cancelled between waking up and running here: whoever cancelled has rescheduled.
            if !Task.isCancelled, !self.document.isDeleted { self.start() }
        }
    }

    /// One save at a time, never cancelled once started.
    @discardableResult
    private func start() -> Task<Bool, Never> {
        timer?.cancel()
        timer = nil
        policy.saveStarted(at: now())
        let task: Task<Bool, Never> = Task {
            let saved = await self.write()
            self.saving = nil
            self.schedule()
            return saved
        }
        saving = task
        return task
    }

    private func write() async -> Bool {
        let content = unannounced || document.hasUnsavedChanges
        unannounced = false
        let undoWasLoaded = document.undoLoaded
        do {
            try await document.saveInBackground()
            // undo.json is written only after it was read, and a save right after opening can be ahead of that.
            if !undoWasLoaded, document.isUnwritten {
                await document.loadUndo()
                try await document.saveInBackground()
            }
        } catch where document.isDeleted {
            return false   // deleted for good while it was being written: nothing to keep, nothing to tell
        } catch where document.hasUnsavedChanges {
            unannounced = unannounced || content   // an edit made meanwhile has set it
            lastError = error.localizedDescription
            // The kind of error: the message can hold a file name that differs each time.
            let kind = error as NSError
            if policy.saveFailed(at: now(), cause: "\(kind.domain) \(kind.code)") { tell() }
            return false
        } catch {
            // Only versions or undo steps are missing. They stay queued; everything the user made is on disk.
        }
        // The document knows whether an edit came after its snapshot; that edit is still unsaved.
        policy.saveSucceeded(stillUnsaved: document.hasUnsavedChanges, at: now())
        lastError = nil
        if content { didSave() }
        return true
    }
}

/// The `DocumentSaver` of every open or unsaved notebook in a library. The app keeps one for its whole life.
@MainActor
public final class DocumentSavers {
    /// Runs after every save of the user's changes (the app schedules sync), not for history or undo alone.
    public var didSave: @MainActor () -> Void = {}

    private let library: LibraryStore
    private struct Weak { weak var saver: DocumentSaver? }
    private var savers: [UUID: Weak] = [:]
    private let now: @MainActor () -> AutosavePolicy.Instant
    private let sleep: @MainActor (AutosavePolicy.Instant) async throws -> Void

    public convenience init(library: LibraryStore) {
        self.init(library: library, now: { .now }, sleep: { try await Task.sleep(until: $0, clock: .continuous) })
    }

    /// Tests pass their own `now` and `sleep`, for every saver.
    init(library: LibraryStore, now: @escaping @MainActor () -> AutosavePolicy.Instant,
         sleep: @escaping @MainActor (AutosavePolicy.Instant) async throws -> Void) {
        self.library = library
        self.now = now
        self.sleep = sleep
        library.saveSoon = { [weak self] in self?.saveSoon($0) ?? false }
    }

    /// For a change made in the library to an open document (`LibraryStore.updateNotebook`).
    private func saveSoon(_ document: NotebookDocument) -> Bool {
        let saver = saver(for: document)
        guard saver.lastError == nil else { return false }
        saver.edited()
        Task { await saver.save() }
        return true
    }

    /// The same saver for every caller while the document is open or unsaved, so a reopened notebook carries on
    /// with the retries (and the error already shown) of the tab that closed.
    public func saver(for document: NotebookDocument) -> DocumentSaver {
        let id = document.notebook.id
        if let saver = savers[id]?.saver, saver.document === document { return saver }
        savers = savers.filter { $0.value.saver != nil }
        let saver = DocumentSaver(document: document, didSave: { [weak self] in self?.didSave() }, now: now, sleep: sleep)
        savers[id] = Weak(saver: saver)
        return saver
    }

    /// Tries every document with anything unwritten once, open in an editor or not. Call when the app goes to the
    /// background. A failure stays scheduled for retry. True when nothing is left unsaved.
    @discardableResult
    public func saveAll() async -> Bool {
        var saved = true
        for document in Array(library.unsavedDocs.values) where !document.isDeleted {
            if await !saver(for: document).save() { saved = false }
        }
        return saved
    }
}
