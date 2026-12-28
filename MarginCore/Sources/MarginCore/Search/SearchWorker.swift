import Foundation
import os
import Synchronization

private let searchLog = Logger(subsystem: "Margin", category: "search")

/// One serial indexing job per library. A replacement waits for cancellation to
/// finish before deleting rows or indexing newer saved content.
public actor SearchWorker {
    private let now: @Sendable () -> ContinuousClock.Instant
    private let readInk: (@Sendable (PageInfo, PageContent) async throws -> [IndexedWord])?

    public init() {
        now = { .now }
        readInk = nil
    }

    /// Tests: a clock they move, and text recognition without Vision.
    init(now: @escaping @Sendable () -> ContinuousClock.Instant,
         readInk: @escaping @Sendable (PageInfo, PageContent) async throws -> [IndexedWord]) {
        self.now = now
        self.readInk = readInk
    }

    /// Tests: an indexer they set up, with its open index.
    init(_ indexer: SearchIndexer) {
        now = { .now }
        readInk = nil
        self.indexer = indexer
        openIndex.withLock { $0 = indexer.index }
    }

    /// How long a page's ink is left alone after it was read. Someone writing saves every few seconds, and each save
    /// changes the ink, so without this the same page goes through text recognition again and again.
    public static func inkSpacing(hot: Bool, lowPower: Bool) -> Duration {
        hot ? .seconds(120) : lowPower ? .seconds(60) : .seconds(30)
    }

    /// When a page's ink was last read, and the strokes its words in the index come from (`SearchIndexer.inkStrokes`).
    /// A page only waits while all of those are still there and where they were: writing adds strokes, but erased words
    /// must not stay findable, and moved ones not at their old place.
    private struct InkRead { var at: ContinuousClock.Instant, strokes: [UUID: Int] }
    /// Not filled by the first pass: it can read a whole library, whose strokes would all stay in memory. A page's
    /// spacing starts with its first read after that pass.
    private var inkRead: [UUID: InkRead] = [:]
    /// When the first page the last pass left waiting may be read.
    private var inkDue: ContinuousClock.Instant?

    /// Passes in a row that skipped a page or notebook they couldn't read.
    private var skippingPasses = 0
    /// How many pages the last pass opened. The stored stamp of every other page still matched its file.
    private(set) var pagesRead = 0

    private var indexer: SearchIndexer?
    /// The same index for queries, which run beside indexing instead of waiting behind 300-600 ms of Vision OCR on
    /// this actor.
    private let openIndex = Mutex<SearchIndex?>(nil)
    /// The notebooks as the last finished pass saw them; nil until one has finished (every notebook is checked then).
    private var indexed: [UUID: NotebookSummary]?
    /// Notebooks read to the end by a first pass that hasn't finished: the next one goes on after them. A save cancels the
    /// running pass, so without this someone writing kept a large library at its start.
    private var checked: [UUID: NotebookSummary] = [:]
    /// Notebooks to go over again although nothing in them changed: a page couldn't be read or waits (`inkSpacing`), or
    /// a pass was cancelled while it wrote their rows.
    private var retry: Set<UUID> = []
    /// The damaged index file was replaced and no pass has finished since: a second one means the disk, not the file.
    private var rebuiltFile = false

    /// Brings the index in line with the saved notebooks. Returns whether it stored or dropped anything.
    /// Damage deeper in the index file only shows while reading it, not on open: the file is then replaced and
    /// everything read again, once until a pass succeeds. Every other index error is thrown and the file kept.
    ///
    /// Ink read less than `inkSpacing` ago isn't read again: the page waits, and `inkWait` says for how long. The
    /// caller then runs another pass. Any later pass picks it up too, also with the same summaries or after a relaunch,
    /// because the page's checkpoint no longer matches its file.
    ///
    /// Reads saved files only. `progress(done, total)` counts pages; the total comes from the summaries and is corrected
    /// as each notebook is read. Holds one decoded notebook at a time.
    public func reconcile(root: URL, summaries next: [NotebookSummary], inkSpacing: Duration = .zero,
                          progress: @Sendable (Int, Int) -> Void) async throws -> Bool {
        do {
            return try await pass(root: root, summaries: next, inkSpacing: inkSpacing, progress: progress)
        } catch let error as SearchIndexError where error.meansUnusableFile && !rebuiltFile {
            guard let damaged = indexer?.index else { throw error } // couldn't even start an empty file
            searchLog.error("Search index is damaged, rebuilding it: \(error.description, privacy: .public)")
            rebuiltFile = true
            indexed = nil // as after a launch: the empty file holds none of these
            checked = [:]
            retry = []
            do { try damaged.rebuild() } catch {
                indexer = nil // closed; the next pass opens the file again
                throw error
            }
            damaged.prepareSimilarTerms()
            return try await pass(root: root, summaries: next, inkSpacing: inkSpacing, progress: progress)
        }
    }

    /// How long until the first page left waiting by the last pass may be read; nil when none waits.
    public var inkWait: Duration? { inkDue.map { max(.zero, now().duration(to: $0)) } }

    /// How long until what the last pass couldn't read is worth another try, without waiting for a notebook to change:
    /// a minute, then twice as long each time, up to an hour (a file that stays damaged). nil when it read everything.
    public var retryWait: Duration? {
        skippingPasses == 0 ? nil : .seconds(min(3600, 60 << min(skippingPasses - 1, 6)))
    }

    private func pass(root: URL, summaries next: [NotebookSummary], inkSpacing: Duration,
                      progress: @Sendable (Int, Int) -> Void) async throws -> Bool {
        inkDue = nil
        pagesRead = 0
        let oldest = now() - Self.inkSpacing(hot: true, lowPower: false)
        inkRead = inkRead.filter { $0.value.at > oldest } // older ones make nothing wait
        let indexer = try openIndexer(root), index = indexer.index
        defer { indexer.pdf.removeAll() } // an open PDF keeps its decoded fonts and images in memory

        let known = try indexed.map { Set($0.keys).union(retry) } ?? index.indexedNotebookIDs()
        for id in known.subtracting(next.map(\.id)) {
            try Task.checkCancellation()
            try index.remove(notebookID: id)
            retry.remove(id)
            checked[id] = nil
            indexed?[id] = nil // if this pass is cancelled and the notebook restored, it must be read again
        }
        let changed = next.filter { s in
            guard let old = indexed?[s.id] ?? checked[s.id], !retry.contains(s.id) else { return true }
            // Not the other fields: opening a notebook (`lastOpenedAt`) never re-parses it.
            return old.modifiedAt != s.modifiedAt || old.title != s.title || old.pageCount != s.pageCount
                || old.deletedAt != s.deletedAt || old.annotatedPages != s.annotatedPages
        }
        var total = changed.reduce(0) { $0 + $1.pageCount }
        var done = 0
        var indexedSomething = false, skipped = false
        if indexed == nil || total > 0 { progress(0, total) }
        for summary in changed {
            try Task.checkCancellation()
            retry.insert(summary.id) // until all of it is done
            let package = Layout.package(root, summary.id)
            let notebook: Notebook
            do {
                notebook = try Layout.readNotebook(package)
            } catch {
                // Damaged, or purged since `next` was taken (the next pass then removes its rows).
                searchLog.error("Skipped notebook \(summary.id, privacy: .public): \(String(describing: error))")
                skipped = true
                total -= summary.pageCount
                progress(done, total)
                continue
            }
            total += notebook.pages.count - summary.pageCount
            if try indexer.indexTitle(notebookID: notebook.id, title: notebook.title) { indexedSomething = true }
            for gone in try index.indexedPageIDs(notebookID: notebook.id).subtracting(notebook.pages.map(\.id)) {
                try Task.checkCancellation()
                try index.remove(pageID: gone)
                indexedSomething = true
            }
            let stamps = (try? index.checkpoints(notebookID: notebook.id)) ?? [:]
            var fresh: [UUID: String] = [:]
            // Also on cancel: these pages were fully indexed from exactly these files.
            // ponytail: assumes nothing else writes a page's rows while this pass runs (true today: passes are serial).
            // If live per-page indexing of unsaved edits is added, it can race this write; re-stamp under the index lock then.
            defer { try? index.setCheckpoints(notebookID: notebook.id, fresh) }
            var complete = true
            for page in notebook.pages {
                try Task.checkCancellation()
                // Stat before reading: a file that changes mid-read keeps its old stamp and is read again next run.
                let stamp = indexer.stamp(page: page, file: Layout.pageFile(package, page.id))
                if stamps[page.id] != stamp {
                    pagesRead += 1
                    do {
                        let result = try await read(page, of: notebook.id, in: package, with: indexer, inkSpacing: inkSpacing)
                        if result.changed { indexedSomething = true }
                        if result.inkWaits { complete = false } else { fresh[page.id] = stamp }
                        // Flush as we go, so a pass killed mid-notebook (jetsam, crash) keeps most of its work.
                        if fresh.count >= 50 {
                            try index.setCheckpoints(notebookID: notebook.id, fresh)
                            fresh.removeAll()
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let error as SearchIndexError {
                        throw error // the index itself is broken (disk full, locked)
                    } catch {
                        searchLog.error("Skipped page \(page.id, privacy: .public): \(String(describing: error))")
                        complete = false
                        skipped = true
                    }
                }
                done += 1
                progress(done, total)
            }
            if complete {
                retry.remove(notebook.id)
                if indexed == nil { checked[notebook.id] = summary }
            }
        }
        indexed = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0) })
        checked = [:]
        skippingPasses = skipped ? skippingPasses + 1 : 0
        rebuiltFile = false
        return indexedSomething
    }

    private func openIndexer(_ root: URL) throws -> SearchIndexer {
        if let indexer { return indexer }
        let index = try SearchIndex(rootURL: root)
        index.prepareSimilarTerms() // in the background, so the first searches find similar words too
        var opened = SearchIndexer(index: index)
        if let readInk { opened.readInk = readInk }
        indexer = opened
        openIndex.withLock { $0 = index }
        return opened
    }

    /// Reads one saved page into the index. Its ink waits when `inkSpacing` says so.
    private func read(_ page: PageInfo, of notebookID: UUID, in package: URL, with indexer: SearchIndexer,
                      inkSpacing: Duration) async throws -> SearchIndexer.PageResult {
        let content = try NotebookDocument.readContent(at: Layout.pageFile(package, page.id), pageID: page.id)
        let pdfURL = page.pdfBacking.map { Layout.assetsDir(package).appending(path: $0.assetID) }
        guard indexed != nil || checked[notebookID] != nil else { // the first pass
            return try await indexer.indexPage(notebookID: notebookID, page: page, content: content, pdfURL: pdfURL)
        }
        let ink = SearchIndexer.inkStrokes(content)
        // Taken out until the call succeeds: after an error it's unknown which strokes were stored.
        var last = inkRead.removeValue(forKey: page.id)
        let due = last.map { $0.at + inkSpacing }
        let onlyAdded = last?.strokes.allSatisfy { ink[$0] == $1 } ?? false
        let result = try await indexer.indexPage(notebookID: notebookID, page: page, content: content, pdfURL: pdfURL,
                                                 inkCanWait: onlyAdded && due.map { now() < $0 } ?? false)
        if result.readInk {
            last = InkRead(at: now(), strokes: ink)
        } else if !result.inkWaits {
            last?.strokes = ink // unchanged, erased, or words known from before
        }
        inkRead[page.id] = last
        if result.inkWaits, let due { inkDue = min(inkDue ?? due, due) }
        return result
    }

    /// Every match in one notebook, per source (the in-document find; no 100-row cap).
    nonisolated public func find(_ query: String, notebookID: UUID) async throws -> NotebookFindResult {
        guard query.count <= 1024, let index = currentIndex() else { return NotebookFindResult() }
        return try await Task.detached(priority: .userInitiated) {
            try index.find(query: query, notebookID: notebookID)
        }.value
    }

    /// The most rows a search of the library returns.
    public static let searchLimit = 100

    nonisolated public func search(_ query: String, notebookID: UUID?) async throws -> [SearchHit] {
        // Bound work and SQLite expression depth for pasted, arbitrarily long input.
        guard query.count <= 1024, let index = currentIndex() else { return [] }
        return try await Task.detached(priority: .userInitiated) {
            try index.search(query: query, notebookID: notebookID, limit: Self.searchLimit)
        }.value
    }

    /// Words of one page that OCR read (typed text is read from the page itself). Empty before the first index pass.
    nonisolated public func words(notebookID: UUID, pageID: UUID, sources: [SearchSource] = [.handwriting, .pdf]) async -> [IndexedWord] {
        guard let index = currentIndex() else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let words = (try? index.words(notebookID: notebookID, pageID: pageID)) ?? [:]
            return sources.flatMap { words[$0] ?? [] }
        }.value
    }

    /// The open index, nil before the first pass. Thread-safe, so Ask AI reads it without holding up this actor.
    nonisolated public func currentIndex() -> SearchIndex? { openIndex.withLock { $0 } }

    /// Differs from an earlier value when a search may now find something else (`SearchIndex.changes`). 0 before the
    /// index is open.
    nonisolated public var indexChanges: Int { currentIndex()?.changes ?? 0 }

    #if DEBUG
    /// UI tests: replaces a page's handwriting words, keeping the stored hash so the indexer doesn't redo OCR.
    /// False until the page has been through OCR once.
    public func seedHandwriting(notebookID: UUID, pageID: UUID, words: [IndexedWord]) throws -> Bool {
        guard let index = indexer?.index, let hash = try index.hash(notebookID: notebookID, pageID: pageID, source: .handwriting) else { return false }
        try index.upsert(notebookID: notebookID, pageID: pageID, source: .handwriting, words: words, hash: hash)
        return true
    }
    #endif

    nonisolated public func matchingPages(for query: LibraryQuery) async throws -> [String: [UUID: Set<UUID>]] {
        guard let index = currentIndex() else { return [:] }
        return try await Task.detached(priority: .userInitiated) {
            var result: [String: [UUID: Set<UUID>]] = [:]
            for case .text(let text) in query.rules { result[text] = try index.matchingPages(query: text) }
            return result
        }.value
    }
}
