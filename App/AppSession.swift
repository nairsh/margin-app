import MarginCore
import SwiftUI

@MainActor @Observable
final class AppSession {
    let shared: SharedLibrary
    var library: LibraryStore { shared.library }
    /// No document open (closed, last tab closed, purged) ends focus mode: the next document opens with its chrome.
    var editor: EditorState? { didSet {
        if editor == nil { focusMode = false; tabs.forgetSplitInFocus() } else { libraryNotice = nil }
    } }
    /// The open document: the one in front, or in the active pane.
    var activeID: UUID? { editor?.document.notebook.id }
    /// A calm message for when no document is open to show it in (`EditorState.notice`).
    var libraryNotice: MToastItem?
    /// One that stays until it is dismissed.
    func tellLibrary(_ text: String) { libraryNotice = MToastItem(message: text, stays: true, identifier: "libraryNotice") }
    /// A sheet, a menu or a question opens: an Undo for what came before it would look like part of it (UX-078). What
    /// stays until it is dismissed is there to be read, so it stays.
    func dropPassingNotices() {
        if libraryNotice?.stays == false { libraryNotice = nil }
        for editor in panes where editor.notice?.offersUndo == true { editor.notice = nil }
    }
    /// Open tabs and the paired split view (frames N12/M5). `editor` is the active document's (the active pane's) editor.
    private(set) var tabs = TabsModel()
    var openTabs: [UUID] { tabs.tabs }
    var split: SplitLayout? {
        get { tabs.split }
        set { tabs.split = newValue }
    }
    /// The editors of open tabs. A tab can be without one: not opened since launch, or let go (`releaseHiddenEditors`).
    private var tabEditors: [UUID: EditorState] = [:]
    /// The page a tab was on when its editor was let go.
    @ObservationIgnored private var releasedPages: [UUID: UUID] = [:]
    var errorMessage: String?
    /// T1: the tag editor showing; nil when closed.
    var tagEditor: TagEditorRequest?
    /// The window's import queue (PDFs and Margin bundles) and its report sheet.
    @ObservationIgnored private(set) lazy var imports = ImportController(session: self)
    var newNotebook = false
    var createdNotebookID: UUID?
    /// Focus mode (phase 6): the editor shows only the page and the floating toolbar. The dock is
    /// remembered per device (`MarginFocusDock`), never synced.
    var focusMode = false
    var focusToolbarState = FocusToolbarState() {
        didSet {
            Prefs.focusDock.save(focusToolbarState.dock.rawValue)
            Prefs.focusExpandedDock.save(focusToolbarState.expandedDock.rawValue)
        }
    }
    /// Focus Mode shows one page, so from split view it shows the active document alone. Leaving it brings the split back.
    func setFocusMode(_ on: Bool) {
        guard on != focusMode else { return }
        if on {
            if split != nil {
                keepPages()
                editor?.endFind()   // the new view doesn't see the change of `focusMode`
                tabs.putSplitAwayForFocus()
                // Nothing would show that it plays. A recording goes on, with its bar.
                if let hidden = inactiveSplitEditor, hidden.audio.recordingSince == nil { hidden.audio.closePlayer() }
            }
            focusMode = true
            return
        }
        focusMode = false
        guard let back = tabs.splitAfterFocus(active: activeID) else { return }
        perform {
            let id = back.id(for: back.activeSide.other)
            keepPages()
            tabEditors[id] = try editorToShow(id)
            split = back
        }
        if split == nil { tabs.forgetSplitInFocus(); persistTabs() }   // the other document can't be opened any more
    }
    /// Before a split comes or goes: that builds the views of the documents on screen again, and a new view starts on page 1.
    private func keepPages() {
        for pane in panes where pane.scrollRequest == nil { pane.scrollRequest = pane.currentPageID }
    }
    /// The library page behind the open notebook (see `LibraryView.location`).
    var location: LibraryRoute? = .home
    private var loaded = false
    private var lastLibraryTab: UUID?
    @ObservationIgnored let window = SessionWindow()

    init(shared: SharedLibrary) {
        self.shared = shared
        if let saved = FocusToolbarState(rawDock: Prefs.focusDock.stored, rawExpandedDock: Prefs.focusExpandedDock.stored) {
            focusToolbarState = saved
        }
    }
    func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }
    func load() {
        guard !loaded else { return }
        do { try shared.load() } catch {
            // A damaged or newer library.json has its own message above the library, with Repair. An alert would say it twice.
            if !library.stoppedOnlyAtLibraryFile { errorMessage = error.localizedDescription }
            return
        }
        perform {
            loaded = true
            shared.register(self)
            tabs = TabsModel(restoring: Prefs.openTabs.value, live: Set(library.notebooks.map(\.id)))
            let active = UUID(uuidString: Prefs.activeTab.value)
            var restoreActiveTab = true
            #if os(iOS)
            if UIDevice.current.userInterfaceIdiom == .pad,
               let start = Prefs.startScreen.stored {
                location = start.location
                lastLibraryTab = active
                restoreActiveTab = false
            }
            #endif
            // A new window of a running app shows the library when another window has that notebook on screen.
            if restoreActiveTab, let active, openTabs.contains(active) { if !isInAnotherWindow(active) { open(active) } }
            else if let id = shared.demoID, !isInAnotherWindow(id) { open(id) }
            #if DEBUG
            applyLaunchState()
            #endif
            persistTabs()
        }
    }
    /// Opens a library selection, reusing the last document tab when requested.
    @discardableResult func openFromLibrary(_ id: UUID, page: UUID? = nil) -> EditorState? {
        var replacement: UUID?
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad, !Prefs.opensInNewTab.value {
            replacement = tabs.reusedTab(forOpening: id, current: activeID, lastLibraryTab: lastLibraryTab)
        }
        #endif
        let shown = open(id, replacing: replacement)
        if let page { shown?.scrollRequest = page }
        return shown
    }

    @discardableResult func openFromLibrary(_ hit: SearchHit) -> EditorState? {
        guard library.summary(hit.notebookID) != nil else { return nil }
        let shown = openFromLibrary(hit.notebookID)
        shown?.showSearchHit(hit)
        return shown
    }

    /// The tour, or the copy of it that is still in the library.
    func tourNotebook() throws -> UUID {
        try (library.notebooks.first { $0.title == TourNotebook.title } ?? TourNotebook.write(to: library)).id
    }
    func openTour() { perform { openFromLibrary(try tourNotebook()) } }

    @discardableResult func open(_ id: UUID) -> EditorState? { open(id, replacing: nil) }
    func isInAnotherWindow(_ id: UUID) -> Bool { shared.window(showing: id, besides: self) != nil }
    /// A tab this window goes to by itself, after a close: the first free one, so no other window comes forward.
    private func openTab(_ id: UUID) {
        if let free = ([id] + openTabs).first(where: { !isInAnotherWindow($0) }) { open(free) }
    }

    /// Returns the editor that shows the notebook now: here, or in the window that already had it on screen, which
    /// comes forward (THE-20). nil when it couldn't be opened.
    private func open(_ id: UUID, replacing replacement: UUID?) -> EditorState? {
        if let other = shared.window(showing: id, besides: self) {
            // Its Focus Mode shows the other side of a split: bring this one back into view.
            if other.activeID != id, other.tabs.splitInFocus?.contains(id) == true { other.setFocusMode(false) }
            if let side = other.split?.side(for: id) { other.activateSplitPane(side) }
            other.window.comeForward { [weak self] in
                self?.errorMessage = "“\(self?.title(id) ?? "")” is open in another window. Switch to that window, or close it first."
            }
            return other.pane(showing: id)
        }
        if let side = split?.side(for: id) {
            activateSplitPane(side)
            return pane(showing: id)
        }
        perform {
            let opening = activeID == id ? nil : Signposts.begin("notebook.open")
            let next = try editorToShow(id)
            // From one side of a split to the other in Focus Mode, a recording goes on as it does in the split.
            let staysInWindow = tabs.splitInFocus?.contains(id) == true
            if let current = editor, current !== next, !leave(current, stopAudio: !staysInWindow) { return }
            if let opening { next.opening = opening }
            editor = next
            tabEditors[id] = next
            if let replaced = tabs.open(id, replacing: replacement) { tabEditors[replaced] = nil }
            shared.sync?.schedule()
            persistTabs()
        }
        return pane(showing: id)
    }
    /// The editor of a tab that is about to be shown. `EditorView` starts on page 1, so an editor that was hidden, or
    /// let go, is asked for the page it was on.
    private func editorToShow(_ id: UUID) throws -> EditorState {
        let next = try shared.editor(for: id)
        let page = releasedPages.removeValue(forKey: id) ?? next.currentPageID
        if !next.isOnScreen, next.scrollRequest == nil, page != next.document.notebook.pages.first?.id { next.scrollRequest = page }
        return next
    }
    func open(notebook id: UUID, page: UUID?) {
        open(id)?.scrollRequest = page
    }
    // MARK: Split view (frames N12/M5)

    /// Opens `id` in split view beside the currently open document (or, with none open, beside the first other
    /// document). A lone PDF takes focus, otherwise the right pane does. Both documents stay open as tabs.
    func openInSplit(_ id: UUID) {
        guard !isInAnotherWindow(id) else { open(id); return }
        perform {
            let free = library.notebooks.map(\.id).filter { !isInAnotherWindow($0) }
            guard library.summary(id) != nil,
                  let (left, right) = tabs.splitPanes(opening: id, current: activeID, live: free)
            else { return }
            let opening = Signposts.begin("notebook.open")
            let leftEditor = try editorToShow(left)
            let rightEditor = try editorToShow(right)
            if let editor, !leave(editor, stopAudio: false) { return }   // it stays on screen, in one of the panes
            (rightEditor === editor ? leftEditor : rightEditor).opening = opening

            let layout = SplitLayout(leftID: left, rightID: right,
                                     leftHasPDF: library.summary(left)?.hasPDF == true,
                                     rightHasPDF: library.summary(right)?.hasPDF == true)
            tabEditors[left] = leftEditor
            tabEditors[right] = rightEditor
            keepPages()
            editor = layout.activeSide == .left ? leftEditor : rightEditor
            focusMode = false
            tabs.showSplit(layout)
            persistTabs()
        }
    }

    /// Makes a pane active: document, page, selection and canvas commands act on it.
    /// Both editors stay mounted. Save pending edits without interrupting a recording.
    func activateSplitPane(_ side: SplitSide) {
        guard var next = split, next.activeSide != side, let target = splitEditor(for: side) else { return }
        if let previous = editor, !leave(previous, stopAudio: false) { return }
        next.activate(side)
        editor = target
        split = next
        persistTabs()
        announceActivePane()
    }

    private func announceActivePane() {
        guard let active = split?.activeID, let title = library.summary(active)?.title else { return }
        AccessibilityNotification.Announcement("\(title), active pane").post()
    }

    /// This window's hand is on that document (a stroke, a dragged selection): in split view its side becomes the active
    /// one, or Undo and the Pencil's double-tap would work on the other document. Called after the gesture: nothing moves under a Pencil that is down.
    func activateSplitPane(of editor: EditorState) {
        if let side = split?.side(for: editor.document.notebook.id) { activateSplitPane(side) }
    }

    /// The split pane that isn't active, also while Focus Mode hides it: it still holds edits, so backgrounding saves it
    /// too, and it can be recording.
    var inactiveSplitEditor: EditorState? {
        if let split { return splitEditor(for: split.activeSide.other) }
        guard let pair = tabs.splitAfterFocus(active: activeID) else { return nil }
        return tabEditors[pair.id(for: pair.activeSide.other)]
    }

    /// The editor for one split pane (retained by its tab before the split is published).
    func splitEditor(for side: SplitSide) -> EditorState? {
        guard let split else { return nil }
        return tabEditors[split.id(for: side)]
    }

    func swapSplitSides() {
        guard split != nil else { return }
        keepPages()
        split?.swap()
        announceActivePane()
    }

    /// Closes one side; the other document stays open full width.
    private func closeSplitSide(_ side: SplitSide) {
        guard split != nil else { return }
        if let closing = splitEditor(for: side), !leave(closing, closing: true) { return }
        keepPages()
        editor = splitEditor(for: side.other)
        self.split = nil
        persistTabs()
    }

    /// Unsplit into two tabs: both documents stay open, the active one stays in front.
    func unsplit() {
        keepPages()
        split = nil
        persistTabs()
    }

    func open(_ hit: SearchHit) {
        guard library.summary(hit.notebookID) != nil else { return }
        open(hit.notebookID)?.showSearchHit(hit)
    }
    func close() {
        guard leaveCurrent() else { return }
        lastLibraryTab = activeID ?? lastLibraryTab
        split = nil
        editor = nil
        persistTabs()
    }
    /// The editor's back button: saves, and only then goes to the library. The notebook stays open when
    /// the save fails (the error is shown) or a new stroke has begun. A tab opened during the save stays in front.
    func returnToLibrary(from editor: EditorState) async {
        guard editor.commitText() else { return }
        let asked = navigation
        await editor.document.checkpointInBackground()
        guard await editor.saveNow(alertAgain: true), navigation == asked, self.editor === editor else { return }
        close()
    }
    private func leaveCurrent() -> Bool {
        guard let editor else { return true }
        return leave(editor, closing: true)
    }
    /// Finishes an editor that is losing focus or closing: text draft committed, checkpoint, saved in background
    /// (retaining the editor strongly until the background save completes so no strokes are lost and tab switching
    /// never blocks the main thread). Also trims caches on backgrounded tabs to bound memory.
    /// `stopAudio: false` keeps a recording running (moving focus between split panes mid-lecture).
    /// `closing`: the user is putting the document away, so a save that still fails is said again. Switching tabs
    /// only shows an error that hasn't been shown yet.
    private func leave(_ editor: EditorState, stopAudio: Bool = true, closing: Bool = false) -> Bool {
        if stopAudio {
            guard editor.audio.stopRecording() else { errorMessage = editor.errorMessage; return false }
            editor.audio.closePlayer()
        }
        guard editor.commitText() else { errorMessage = editor.errorMessage; return false }
        shared.toolOptions.flushOptionsSave()
        let sync = shared.sync
        let shouldTrim = stopAudio
        Task { [weak self] in
            await editor.document.checkpointInBackground()
            let saved = await editor.saveNow(alertAgain: closing)
            if saved {
                // Back on screen already (quick tab switches): its pages would be read again on the main thread.
                if shouldTrim { self?.keepWarm(editor) ?? editor.trimMemory(keepVisible: false) }
                sync?.schedule()
            } else if let self, let message = editor.errorMessage {
                // The editor may be off screen by now: show its error (e.g. disk full) on the session alert instead,
                // so closing a tab never hides a failure. `SharedLibrary.savers` keeps retrying without the editor.
                self.errorMessage = message
                editor.errorMessage = nil
            }
        }
        return true
    }

    /// Hidden notebooks whose pages stay in memory, the last one left at the end: going back and forth between two or three
    /// reads nothing again (THE-140). A memory warning lets them go too.
    private var warm: [WeakWarmEditor] = []
    private struct WeakWarmEditor { weak var editor: EditorState? }
    private static let warmLimit = 2
    private func keepWarm(_ editor: EditorState) {
        warm.removeAll { $0.editor == nil || $0.editor === editor }
        warm.append(WeakWarmEditor(editor: editor))
        while warm.count > Self.warmLimit {
            guard let cold = warm.removeFirst().editor, !panes.contains(where: { $0 === cold }) else { continue }
            cold.trimMemory(keepVisible: false)
        }
    }

    /// Lets saved editors of hidden tabs go, and purges the caches of the others, renderer caches, thumbnails and
    /// images. Every window does this. iOS only: the Mac sends no memory warning.
    func handleMemoryWarning() {
        warm = []
        releaseHiddenEditors()
        shared.trimMemory()
        PageRenderer.clearCaches()
        PagePictures.clear()
        Task {
            await ThumbnailCache.shared.removeAll()
            await ImageAssetCache.shared.removeAll()
            // A tab left a moment ago may still be saving.
            await shared.savers.saveAll()
            releaseHiddenEditors()
        }
    }
    /// The tabs stay; opening one builds its editor again. One that another window or a running task still holds lives
    /// on, and `SharedLibrary.editor(for:)` returns that one, so a notebook never has two.
    private func releaseHiddenEditors() {
        for id in tabs.releasable(tabEditors.mapValues(\.holds), active: activeID) {
            releasedPages[id] = tabEditors[id]?.currentPageID
            tabEditors[id] = nil
        }
    }

    /// Notebooks trashed on another device that stay open until a stroke or a recording ends.
    private var waiting: Set<UUID> = []
    /// nil = none is waiting; false = a stroke or recording ended, or its notebook was put away, so `pruneTabs` can go
    /// on (`MarginScene` watches it).
    var waitingIsBusy: Bool? {
        guard !waiting.isEmpty else { return nil }
        return waiting.isSubset(of: panes.filter(\.isBusy).map(\.document.notebook.id))
    }
    /// The editors on screen, the active one first.
    private var panes: [EditorState] { [editor, inactiveSplitEditor].compactMap { $0 } }
    func pane(showing id: UUID) -> EditorState? { panes.first { $0.document.notebook.id == id } }

    /// Tabs whose notebook was trashed or deleted (here, in another window, or by sync) close. `TrashedInWindow`
    /// decides what closes and what is said.
    func pruneTabs() {
        let live = Set(library.notebooks.map(\.id)), panes = self.panes.filter { !$0.document.isDeleted }
        var trashed: [TrashedInWindow.Notebook] = []
        for pane in panes where !live.contains(pane.document.notebook.id) {
            let id = pane.document.notebook.id, recording = pane.audio.recordingSince != nil
            let decision = library.closeTrashedEditor(id, busy: pane.isBusy) {
                #if os(macOS)
                // A click still waiting for a second one is ink. Written later, it would bring the notebook back.
                NotificationCenter.default.post(name: .marginFinishPendingClick, object: nil)
                #endif
                return leave(pane, stopAudio: false, closing: true)
            }
            trashed.append(.init(id: id, decision: decision, isRecording: recording))
        }
        // The user put it away while it waited, which ended the recording: it is in no pane, but still has to be said.
        for id in waiting where library.trashedTitle(id) != nil && !panes.contains(where: { $0.document.notebook.id == id }) {
            trashed.append(.init(id: id, decision: library.closeTrashedEditor(id, busy: false, lastEdit: { true })))
        }
        let shown = activeID
        let window = TrashedInWindow(trashed, waiting: waiting, live: live, tabs: tabs, active: shown)
        for pane in panes where window.closing.contains(pane.document.notebook.id) && !pane.audio.stopRecording() { errorMessage = pane.errorMessage }
        // Closed, or it doesn't close after all (written in, restored).
        for id in waiting.subtracting(window.waiting) where tabEditors[id]?.notice?.text == TrashRetention.waitingNotice(title: title(id)) {
            tabEditors[id]?.notice = nil
        }
        if waiting != window.waiting { waiting = window.waiting }
        // A split pane whose document is gone (trashed, purged by sync) ends the split; its tab closes.
        let closedTabs = tabs.prune(live: window.live)
        // Purged while open (by sync or another window): it can't save any more, so it closes without saving and
        // the recovered copy, if sync made one, opens in its place.
        if let current = editor, current.document.isDeleted {
            let id = current.document.notebook.id
            _ = current.audio.stopRecording()
            current.audio.closePlayer()
            editor = nil
            tabEditors[id] = nil
            if let copy = shared.recoveredCopies[id] ?? library.recoveredCopies[id], library.summary(copy) != nil {
                openTab(copy)
                // Say why the notebook changed under the user; the library's banner for it is then answered.
                if let next = editor, next.document.notebook.id == copy {
                    next.notice = EditorNotice(text: "This notebook was deleted on another device. Your changes were kept in “\(next.document.notebook.title)”.")
                    shared.dismissRecovery(id)
                }
            }
        } else if window.shown != shown {
            editor = nil
            if let next = window.shown { openTab(next) }
        }
        if closedTabs || !window.closing.isEmpty {
            tabEditors = tabEditors.filter { window.live.contains($0.key) }
            persistTabs()
        }
        // Another window showing the same notebook may have said it already.
        for message in window.messages(title: title, recorded: library.recordedInTrash) where pane(for: message.about)?.notice?.text != message.text {
            show(message.text, about: message.about)
        }
    }
    private func title(_ id: UUID) -> String { library.trashedTitle(id) ?? library.summary(id)?.title ?? "" }
    private func pane(for id: UUID) -> EditorState? {
        let place = tabs.pane(for: id, active: activeID)
        return panes.first { $0.document.notebook.id == place }
    }
    /// Shows a calm message where the user can see it: `TabsModel.pane(for:active:)`, or the library.
    func show(_ text: String, about id: UUID) {
        if let pane = pane(for: id) { pane.notice = EditorNotice(text: text) } else { tellLibrary(text) }
    }
    /// The error of an editor that is off screen by now is shown here instead (an import that ended late).
    func showError(of editor: EditorState) {
        guard let message = editor.errorMessage, !panes.contains(where: { $0 === editor }) else { return }
        errorMessage = message
        editor.errorMessage = nil
    }
    func closeTab(_ id: UUID) {
        pruneTabs()
        // Closing a split pane's tab closes that side; the other document takes the window.
        if let split, let side = split.side(for: id) {
            closeSplitSide(side)
            guard self.split == nil else { return }   // the closing side couldn't save: keep it open
            tabs.close(id)
            tabEditors[id] = nil
            persistTabs()
            return
        }
        if let hidden = inactiveSplitEditor, hidden.document.notebook.id == id, !leave(hidden, closing: true) { return }
        if activeID == id {
            guard leaveCurrent() else { return }
            let next = tabs.close(id)
            editor = nil
            if let next { openTab(next) }
        } else { tabs.close(id) }
        tabEditors[id] = nil
        persistTabs()
    }
    /// Every "Move to Recently Deleted": closes the tabs of what went, then says so with an Undo that brings the
    /// documents back to their folders, and the one that was open back on screen.
    func moveToRecentlyDeleted(_ ids: Set<UUID>) {
        let live = ids.filter { library.summary($0) != nil }, shown = activeID
        perform { try library.trashNotebooks(live) }
        let gone = live.filter { library.summary($0) == nil }
        guard let first = gone.first else { return }
        for id in gone where openTabs.contains(id) { closeTab(id) }
        let text = gone.count > 1 ? "\(gone.count) documents moved to Recently Deleted."
            : TrashRetention.movedNotice(title: title(first), withRecording: library.recordedInTrash(first))
        // Instead of the plain "so it was closed" that closing the tab left here.
        offerUndo(text, identifier: "undoDeleteButton") { session in
            session.perform { try session.library.restoreNotebooks(gone) }
            if let shown, gone.contains(shown), session.library.summary(shown) != nil { session.open(shown) }
        }
    }
    /// Every Restore: says where the documents went, in place of a message about something before it (UX-036).
    func restore(_ ids: Set<UUID>) {
        libraryNotice = nil
        perform { try library.restoreNotebooks(ids) }
        let back = ids.compactMap { library.summary($0) }
        guard !back.isEmpty else { return }
        let places = Set(back.map { library.primaryFolder(in: $0.folderIDs)?.name })
        libraryNotice = MToastItem(message: TrashRetention.restoredNotice(titles: back.map(\.title), folders: places), identifier: "libraryNotice")
    }
    /// A tag for documents dropped on it, with an Undo that takes it off the ones that didn't have it.
    func addTag(_ tag: Tag, to ids: Set<UUID>) {
        let new = ids.filter { library.summary($0)?.tagIDs.contains(tag.id) == false }
        guard let first = new.first else {
            if let first = ids.first { libraryNotice = MToastItem(message: "“\(title(first))” already has the tag “\(tag.name)”.", identifier: "libraryNotice") }
            return
        }
        do { try library.setTag(tag.id, on: true, for: new) } catch { errorMessage = error.localizedDescription; return }
        let what = new.count > 1 ? "\(new.count) documents" : "“\(title(first))”"
        offerUndo("\(what) tagged “\(tag.name)”.", identifier: "undoTagButton") { session in
            session.perform { try session.library.setTag(tag.id, on: false, for: new) }
        }
    }
    /// "Move…" (`LibraryStore.moveNotebooks`), with an Undo that puts each document back into the folders it left and
    /// takes it out of the one it went to. When it fails partway, the Undo covers what was moved, and the error is thrown.
    func moveDocuments(_ ids: Set<UUID>, toFolder target: UUID?, from source: UUID?) throws {
        let before = Dictionary(uniqueKeysWithValues: ids.compactMap { id in library.summary(id).map { (id, $0.folderIDs) } })
        let moved = Result { try library.moveNotebooks(ids, toFolder: target, from: source) }
        defer { offerUndoOfMove(from: before, to: target) }
        try moved.get()
    }
    private func offerUndoOfMove(from before: [UUID: Set<UUID>], to target: UUID?) {
        let changes = before.filter { library.summary($0.key)?.folderIDs != $0.value }
        guard let first = changes.keys.first else { return }
        let place = target.flatMap { library.folder(for: $0)?.name } ?? "Home"
        let what = changes.count > 1 ? "\(changes.count) documents" : "“\(title(first))”"
        let after = changes.keys.reduce(into: [UUID: Set<UUID>]()) { $0[$1] = library.summary($1)?.folderIDs }
        offerUndo("\(what) moved to “\(place)”.", identifier: "undoMoveButton") { session in
            for (id, old) in changes {   // one that fails doesn't stop the others
                guard let new = after[id] else { continue }
                session.perform { try session.library.undoMove(id, from: old, to: new) }
            }
        }
    }
    /// Says what was done where the user can see it: in the open document, else in the library.
    private func offerUndo(_ text: String, identifier: String, _ undo: @escaping @MainActor @Sendable (AppSession) -> Void) {
        let run: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            libraryNotice = nil
            undo(self)
        }
        if let editor { editor.notice = EditorNotice(text: text, undo: run) } else {
            libraryNotice = MToastItem(message: text, actionTitle: "Undo", actionIdentifier: identifier, action: { run() }, identifier: "libraryNotice")
        }
    }
    func moveTab(_ id: UUID, to index: Int) {
        tabs.move(id, to: index)
        persistTabs()
    }
    /// The notebooks on screen at the last change of tabs, to notice one leaving.
    @ObservationIgnored private var onScreen: [UUID: EditorState] = [:]
    /// Recording and playback end when their notebook leaves this window, not when the window around it changes (THE-21).
    private func stopHiddenAudio() {
        let shown = tabs.onScreen(active: activeID)
        let hidden = onScreen.filter { !shown.contains($0.key) }.map(\.value)
        onScreen = tabEditors.filter { shown.contains($0.key) }
        for gone in hidden {
            gone.opening?.cancel()   // closed before its first tile
            let wasRecording = gone.audio.recordingSince != nil, saved = gone.audio.stopRecording()
            gone.audio.closePlayer()
            if !saved { errorMessage = gone.errorMessage }
            // Back in the library there is no notice to show it in: the notebook says it when it is opened again.
            // One that is in the trash closes now, and `pruneTabs` says what became of the recording.
            else if wasRecording, !waiting.contains(gone.document.notebook.id) { (editor ?? gone).notice = EditorNotice(text: "The recording in “\(gone.document.notebook.title)” stopped and was saved, because the notebook left the screen.") }
        }
    }
    /// Counts every change of tabs or panes, so a wait can tell that the user has gone somewhere else since.
    @ObservationIgnored private var navigation = 0
    private func persistTabs() {
        navigation += 1
        stopHiddenAudio()
        releasedPages = releasedPages.filter { openTabs.contains($0.key) }
        // For the next launch: a window at the library doesn't hide what another window has open.
        let window = editor == nil ? shared.windowWithEditor(besides: self) ?? self : self
        Prefs.openTabs.save(window.openTabs.map(\.uuidString))
        Prefs.activeTab.save(window.activeID?.uuidString)
    }
    func openCreatedNotebook() {
        guard let id = createdNotebookID else { return }
        createdNotebookID = nil
        open(id)
    }
}

extension ColorRGBA {
    /// A colour from the system colour picker, as sRGB.
    init(_ color: Color, alpha: UInt8 = 255) {
        let c = color.resolve(in: EnvironmentValues())
        func byte(_ part: Float) -> UInt8 { UInt8(max(0, min(1, part)) * 255) }
        self.init(r: byte(c.red), g: byte(c.green), b: byte(c.blue), a: alpha)
    }
    var swiftUIColor: Color { Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255) }
}
