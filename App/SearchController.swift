import Foundation
import MarginCore
import Observation

@MainActor @Observable
final class SearchController {
    private let worker = SearchWorker()
    private var indexing: Task<Void, Never>?
    private var generation = 0
    private var gate = IndexingGate()
    private var passActive = false
    /// The pass that reads the pages the last one left waiting (`SearchWorker.inkSpacing`).
    private var followUp: (task: Task<Void, Never>, library: LibraryStore)?
    /// The pass that tries again what the last one couldn't read (`SearchWorker.retryWait`).
    private var retry: Task<Void, Never>?
    /// A pass is waiting or running; false once the index has caught up with every save, or the latest pass failed
    /// (`errorMessage`).
    var isIndexing: Bool { passActive || followUp != nil }
    var progress: (done: Int, total: Int)?
    /// Changes when the index has new words, or lost some: not with every save, since most only add ink that waits.
    private(set) var revision = 0
    /// `SearchWorker.indexChanges` at the last `revision`.
    @ObservationIgnored private var seenChanges = 0
    var errorMessage: String?

    /// `everyPage`: also read ink that was read a moment ago, for a caller that needs the newest words.
    func refresh(_ library: LibraryStore, immediately: Bool = false, everyPage: Bool = false) {
        let summaries = library.savedNotebooks
        guard gate.startPass(for: summaries, immediately: immediately) else { return }

        followUp?.task.cancel()
        followUp = nil
        retry?.cancel()
        retry = nil
        generation += 1
        let token = generation
        passActive = true
        progress = nil
        let previous = indexing
        previous?.cancel()
        let root = library.rootURL, worker = worker
        indexing = Task { [weak self] in
            await previous?.value
            do {
                // Back off gently under thermal pressure or Low Power Mode to protect battery and UI smoothness.
                let thermal = ProcessInfo.processInfo.thermalState
                let hot = thermal == .serious || thermal == .critical
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                let inkSpacing: Duration = everyPage ? .zero : SearchWorker.inkSpacing(hot: hot, lowPower: lowPower)
                if !immediately {
                    let delay: Duration = hot ? .seconds(8) : (lowPower ? .seconds(4) : .seconds(2))
                    try await Task.sleep(for: delay)
                }
                try Task.checkCancellation()
                #if DEBUG
                if TestHooks.current.forceIndexFailure {
                    throw CocoaError(.fileReadCorruptFile)
                }
                #endif
                let result = try await withProgress { [weak self] done, total in
                    guard let self, generation == token, passActive else { return }
                    let before = progress?.done ?? 0
                    progress = (done, total)
                    // Refresh the results every 10 pages (a step can be skipped, so count tens, not multiples of 10).
                    if done / 10 != before / 10 || done == total { noteIndexChanges() }
                } _: { progress in
                    let job = Task.detached(priority: .utility) { () -> (changed: Bool, inkWait: Duration?, retryWait: Duration?) in
                        let changed = try await worker.reconcile(root: root, summaries: summaries, inkSpacing: inkSpacing, progress: progress)
                        return (changed, await worker.inkWait, await worker.retryWait)
                    }
                    return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                }
                guard let self, self.generation == token else { return }
                self.progress = nil
                self.passActive = false
                self.errorMessage = nil
                self.gate.passEnded(failed: false)
                if let wait = result.inkWait { self.scheduleFollowUp(library, after: wait) }
                if let wait = result.retryWait { self.retry = self.pass(library, after: wait) }
                self.noteIndexChanges()
            } catch is CancellationError {
                // The next job waits for this job to finish before writing. It also reports what this one stored.
            } catch {
                // The next pass may open the index anew, and count from the start. Also when it has replaced this one.
                self?.seenChanges = -1
                guard let self, self.generation == token else { return }
                self.progress = nil
                self.passActive = false
                self.gate.passEnded(failed: true)
                self.errorMessage = "Search can’t find all your notes right now. Your notes are safe."
            }
        }
    }

    private func noteIndexChanges() {
        let changes = worker.indexChanges
        guard changes != seenChanges else { return }
        seenChanges = changes
        revision += 1
    }

    /// Any newer pass replaces this one, and reads the waiting pages itself or schedules the next.
    private func scheduleFollowUp(_ library: LibraryStore, after wait: Duration) {
        followUp = (pass(library, after: wait), library)
    }

    private func pass(_ library: LibraryStore, after wait: Duration) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.refresh(library, immediately: true)
        }
    }

    /// Someone is searching: pages that wait are read now. The results refresh when they are in (`revision`).
    private func readWaitingPages(for query: String) {
        guard let followUp, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        refresh(followUp.library, immediately: true, everyPage: true)
    }

    func find(_ query: String, notebookID: UUID) async throws -> NotebookFindResult {
        readWaitingPages(for: query)
        return try await worker.find(query, notebookID: notebookID)
    }
    func search(_ query: String, notebookID: UUID? = nil) async throws -> [SearchHit] {
        readWaitingPages(for: query)
        return try await worker.search(query, notebookID: notebookID)
    }
    func words(notebookID: UUID, pageID: UUID) async -> [IndexedWord] {
        await worker.words(notebookID: notebookID, pageID: pageID)
    }
    func handwriting(notebookID: UUID, pageID: UUID) async -> [IndexedWord] {
        await worker.words(notebookID: notebookID, pageID: pageID, sources: [.handwriting])
    }

    /// Indexes saved changes now and returns the index once nothing newer is waiting. Ask AI reads only the
    /// index, so the caller saves the open document first. nil when the index can't be opened.
    func currentIndex(_ library: LibraryStore) async -> SearchIndex? {
        // A save also triggers the library's delayed refresh, which replaces this one; start again without the
        // delay then. Three rounds at most, so constant edits elsewhere can't hold the answer up.
        for _ in 0..<3 {
            refresh(library, immediately: true, everyPage: true)
            let job = indexing
            await job?.value
            if Task.isCancelled || indexing == job { break }
        }
        return worker.currentIndex()
    }

    #if DEBUG
    func seedHandwriting(_ library: LibraryStore, notebookID: UUID, pageID: UUID, words: [IndexedWord]) async {
        // Retries: launch-time refreshes can replace the first pass before page 1 has been through OCR.
        for _ in 0..<60 {
            _ = await currentIndex(library)
            if (try? await worker.seedHandwriting(notebookID: notebookID, pageID: pageID, words: words)) == true { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        revision += 1
    }
    #endif
    func matchingPages(for query: LibraryQuery) async throws -> [String: [UUID: Set<UUID>]] {
        // No text rule: nothing to look up, so don't queue behind indexing on the worker.
        guard !query.texts.isEmpty else { return [:] }
        readWaitingPages(for: query.texts.joined(separator: " "))
        // What is known now, instead of nothing until every page is read: that takes minutes after importing a long PDF.
        // `revision` brings the rest. Text rules only ever add matches, so only words erased
        // a moment ago can show too much until then, as in search.
        if worker.currentIndex() == nil { await indexing?.value }
        return try await worker.matchingPages(for: query)
    }
}
