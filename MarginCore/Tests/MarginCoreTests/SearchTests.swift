import CoreGraphics
import CoreText
import Foundation
import SQLite3
import Testing
@testable import MarginCore

private func tempIndex() throws -> SearchIndex {
    let dir = testTempURL("MarginSearchTests")
    return try SearchIndex(rootURL: dir)
}

/// Runs `sql` on a search file through a connection of its own. Returns the first column of the rows.
@discardableResult
private func sqlite(_ url: URL, _ sql: String) -> [String] {
    var db: OpaquePointer?
    #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    var rows: [String] = []
    let result = withUnsafeMutablePointer(to: &rows) { out in
        sqlite3_exec(db, sql, { out, _, values, _ in
            if let value = values?[0] { out?.assumingMemoryBound(to: [String].self).pointee.append(String(cString: value)) }
            return 0
        }, out, nil)
    }
    #expect(result == SQLITE_OK)
    return rows
}

/// The `terms` table as it is in the file, sorted.
private func termsInFile(_ index: SearchIndex) -> [String] { sqlite(index.url, "SELECT term FROM terms").sorted() }

/// Words laid out left to right, 10 points apart, so each has a distinct rect.
private func words(_ text: String, y: CGFloat = 0) -> [IndexedWord] {
    text.split(separator: " ").enumerated().map { i, w in
        IndexedWord(text: String(w), rect: CGRect(x: CGFloat(i) * 10, y: y, width: 8, height: 12))
    }
}

// MARK: Query parsing

@Test func ftsQueryEscapesEverything() {
    #expect(SearchIndex.ftsQuery("") == nil)
    #expect(SearchIndex.ftsQuery("   ") == nil)
    #expect(SearchIndex.ftsQuery("* - \"\" ()") == nil)
    #expect(SearchIndex.ftsQuery("cat") == "\"cat\"*")
    #expect(SearchIndex.ftsQuery("cats AND dogs") == "\"cats\"* \"AND\"* \"dogs\"*")
    #expect(SearchIndex.ftsQuery("-cat NOT dog*") == "\"-cat\"* \"NOT\"* \"dog*\"*")
    #expect(SearchIndex.ftsQuery("\"hello world\" foo") == "\"hello world\" \"foo\"*")
    #expect(SearchIndex.ftsQuery("“smart quotes”") == "\"smart quotes\"")
    #expect(SearchIndex.ftsQuery("open \"phrase never closed") == "\"open\"* \"phrase never closed\"")
    #expect(SearchIndex.ftsQuery("Größe café 日本") == "\"Größe\"* \"café\"* \"日本\"*")
}

@Test func hostileQueriesNeverThrow() throws {
    let index = try tempIndex()
    try index.upsert(notebookID: UUID(), pageID: UUID(), source: .typed, words: words("alpha beta gamma"), hash: "h")
    // Handwriting too, so the similar-match query runs on the same input.
    try index.upsert(notebookID: UUID(), pageID: UUID(), source: .handwriting, words: words("delta epsilon zeta"), hash: "w")
    for q in ["\"", "\"\"\"", "a AND", "OR", "NEAR(a b)", "col:alpha", "alpha*)", "(", "^alpha", "a'b", "🙂", "-", "*", "''", "\\", "%_", "a\u{0}b", "\"a\u{0}", "\u{7}",
              "{text}:delta", "delta OR", "(deltaa", "epsilom)", "\"zeta"] {
        _ = try index.search(query: q, limit: 10)
    }
    #expect(try index.search(query: "epsilom", limit: 10).count == 1) // similar to epsilon
    #expect(try index.search(query: "AND", limit: 10).isEmpty)
    #expect(try index.search(query: "-alpha", limit: 10).count == 1)
}

// MARK: Matching

@Test func prefixPhraseAndDiacritics() throws {
    let index = try tempIndex()
    let nb = UUID(), p1 = UUID(), p2 = UUID()
    try index.upsert(notebookID: nb, pageID: p1, source: .typed, words: words("the quick brown fox jumps"), hash: "1")
    try index.upsert(notebookID: nb, pageID: p2, source: .handwriting, words: words("brown quick Café crème"), hash: "2")

    #expect(Set(try index.search(query: "qui").map(\.pageID)) == [p1, p2])
    #expect(try index.search(query: "\"quick brown\"").map(\.pageID) == [p1])
    #expect(try index.search(query: "brown fox").map(\.pageID) == [p1])
    #expect(try index.search(query: "cafe").map(\.pageID) == [p2])
    #expect(try index.search(query: "CREME").map(\.pageID) == [p2])
    #expect(try index.search(query: "café").first?.source == .handwriting)
    #expect(try index.search(query: "zebra").isEmpty)
}

@Test func everyOccurrenceOnAPageHasARect() throws {
    let index = try tempIndex()
    let nb = UUID(), page = UUID()
    try index.upsert(notebookID: nb, pageID: page, source: .typed, words: words("cat dog cat bird cats", y: 50), hash: "h")
    let hit = try #require(try index.search(query: "cat").first)
    #expect(hit.matchRects == [0, 2, 4].map { CGRect(x: CGFloat($0) * 10, y: 50, width: 8, height: 12) })
    #expect(String(hit.snippet.characters).contains("cat dog"))
    #expect(hit.snippet.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })

    // A phrase marks every word of every occurrence.
    try index.upsert(notebookID: nb, pageID: page, source: .typed, words: words("red car blue car red car"), hash: "h2")
    #expect(try index.search(query: "\"red car\"").first?.matchRects.map(\.minX) == [0, 10, 40, 50])
}

@Test func wordsWithPunctuationAndSpacesKeepTheirRects() throws {
    let index = try tempIndex()
    let w = [IndexedWord(text: "e-mail", rect: CGRect(x: 1, y: 1, width: 1, height: 1)),
             IndexedWord(text: "two words", rect: CGRect(x: 2, y: 2, width: 1, height: 1)),
             IndexedWord(text: " ", rect: .zero),
             IndexedWord(text: "mail", rect: CGRect(x: 3, y: 3, width: 1, height: 1))]
    try index.upsert(notebookID: UUID(), pageID: UUID(), source: .typed, words: w, hash: "h")
    #expect(try index.search(query: "mail").first?.matchRects.map(\.minX) == [1, 3])
    #expect(try index.search(query: "twowords").first?.matchRects.map(\.minX) == [2])
}

// MARK: Upsert and removal

@Test func upsertReplacesAndRemoveDeletes() throws {
    let index = try tempIndex()
    let nb = UUID(), other = UUID(), p1 = UUID(), p2 = UUID()
    try index.upsert(notebookID: nb, pageID: p1, source: .typed, words: words("apple"), hash: "a")
    try index.upsert(notebookID: nb, pageID: p1, source: .handwriting, words: words("apple"), hash: "b")
    try index.upsert(notebookID: nb, pageID: p1, source: .typed, words: words("banana"), hash: "c")
    #expect(try index.search(query: "apple").map(\.source) == [.handwriting])
    #expect(try index.search(query: "banana").count == 1)
    #expect(try index.hash(notebookID: nb, pageID: p1, source: .typed) == "c")

    try index.upsert(notebookID: nb, pageID: p2, source: .typed, words: words("cherry"), hash: "d")
    try index.upsert(notebookID: other, pageID: UUID(), source: .typed, words: words("cherry"), hash: "e")
    try index.upsert(notebookID: nb, pageID: nil, source: .title, words: words("cherry notebook"), hash: "t")
    #expect(try index.search(query: "cherry").count == 3)
    #expect(try index.search(query: "cherry", notebookID: other).count == 1)
    let title = try #require(try index.search(query: "notebook").first)
    #expect(title.pageID == nil && title.source == .title && title.matchRects.isEmpty)

    try index.remove(pageID: p1)
    #expect(try index.search(query: "apple").isEmpty && index.search(query: "banana").isEmpty)
    #expect(try index.hash(notebookID: nb, pageID: p1, source: .typed) == nil)
    try index.remove(notebookID: nb)
    #expect(try index.search(query: "cherry").map(\.notebookID) == [other])
}

// MARK: Rebuild

@Test func otherSchemaVersionIsRebuilt() throws {
    let index = try tempIndex()
    try index.upsert(notebookID: UUID(), pageID: UUID(), source: .typed, words: words("persist"), hash: "h")
    let url = index.url
    sqlite(url, "PRAGMA user_version=99")

    let reopened = try SearchIndex(url: url)
    #expect(try reopened.search(query: "persist").isEmpty)
    try reopened.upsert(notebookID: UUID(), pageID: UUID(), source: .typed, words: words("fresh"), hash: "h")
    #expect(try reopened.search(query: "fresh").count == 1)
    // Same version: data stays.
    #expect(try SearchIndex(url: url).search(query: "fresh").count == 1)
}

@Test func corruptFileIsRecreated() throws {
    let dir = testTempURL("MarginSearchTests")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appending(path: "search.sqlite")
    try Data(repeating: 0x5A, count: 64 * 1024).write(to: url)
    try Data("junk".utf8).write(to: URL(fileURLWithPath: url.path + "-wal"))
    let index = try SearchIndex(url: url)
    try index.upsert(notebookID: UUID(), pageID: UUID(), source: .typed, words: words("works"), hash: "h")
    #expect(try index.search(query: "works").count == 1)
}

/// Only damage may delete the file (THE-89): a rebuild reads all handwriting again.
@Test func onlyDamageMeansTheSearchFileIsUnusable() {
    let ioErrShmSize: Int32 = SQLITE_IOERR | (19 << 8), corruptVtab: Int32 = SQLITE_CORRUPT | (1 << 8)
    for code in [SQLITE_CORRUPT, SQLITE_NOTADB, corruptVtab] {
        #expect(SearchIndexError(code: code, description: "").meansUnusableFile, "\(code)")
    }
    for code in [SQLITE_BUSY, SQLITE_LOCKED, SQLITE_FULL, SQLITE_IOERR, ioErrShmSize, SQLITE_CANTOPEN, SQLITE_PERM, SQLITE_READONLY,
                 SQLITE_AUTH, SQLITE_NOMEM, SQLITE_PROTOCOL, SQLITE_ERROR] {
        #expect(!SearchIndexError(code: code, description: "").meansUnusableFile, "\(code)")
    }
}

/// Overwrites part of a file in place.
private func overwrite(_ url: URL, at offset: UInt64, _ bytes: Data) throws {
    let handle = try FileHandle(forUpdating: url)
    try handle.seek(toOffset: offset)
    try handle.write(contentsOf: bytes)
    try handle.close()
}

/// A closed `search.sqlite` with the word "persist" in it.
private func closedSearchFile() throws -> URL {
    let index = try tempIndex()
    try index.upsert(notebookID: UUID(), pageID: UUID(), source: .typed, words: words("persist"), hash: "h")
    return index.url
}

@Test func aLockedSearchFileIsKept() throws {
    let url = try closedSearchFile()
    var db: OpaquePointer?
    #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
    // Exclusive locking keeps readers out too, which a plain write lock in WAL mode doesn't.
    #expect(sqlite3_exec(db, "PRAGMA locking_mode=EXCLUSIVE; BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)
    let error = #expect(throws: SearchIndexError.self) { try SearchIndex(url: url) } // after the 2 s busy timeout
    #expect(error?.code == SQLITE_BUSY)
    #expect(sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)
    #expect(try SearchIndex(url: url).search(query: "persist").count == 1)
}

/// Indexes the whole library. The index is closed on return.
@MainActor
private func fillSearchFile(_ store: LibraryStore) async throws -> Int {
    try await SearchIndexer(index: try SearchIndex(rootURL: store.rootURL)).reindexAll(store)
}

/// A pass that can't open the index fails, and the next one goes on with the same rows instead of reading every page.
@MainActor
@Test func aSearchFileThatCannotBeOpenedIsKeptAndTheNextPassUsesIt() async throws {
    let store = try freshStore(), root = store.rootURL
    let doc = try store.newNotebook("Botany").doc
    try doc.type("photosynthesis")
    #expect(try await fillSearchFile(store) == 1)

    // SQLite can't create its shared-memory file: SQLITE_CANTOPEN, as with missing permissions, also when run as root.
    let shm = root.appending(path: "search.sqlite-shm", directoryHint: .notDirectory)
    try? FileManager.default.removeItem(at: shm)
    try FileManager.default.createSymbolicLink(atPath: shm.path, withDestinationPath: root.path + "/missing/file")
    let worker = SearchWorker()
    let error = await #expect(throws: SearchIndexError.self) { try await store.index(with: worker) }
    #expect(error?.code == SQLITE_CANTOPEN)

    try FileManager.default.removeItem(at: shm)
    #expect(try await !store.index(with: worker), "no page is read again")
    #expect(try await worker.count("photosynthesis") == 1)
}

/// Damage inside a file that still starts like a database, and tables without a version: all start empty.
@Test func damagedSearchFilesAreRecreated() throws {
    let damaged = try closedSearchFile(), badFormat = try closedSearchFile(), unversioned = try closedSearchFile()
    for url in [damaged, badFormat] {
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }
    try overwrite(damaged, at: 100, Data(repeating: 0xFF, count: 3996)) // past the file header, into the list of tables
    try overwrite(badFormat, at: 47, Data([9])) // the header's schema format, 1 to 4: SQLite only says SQLITE_ERROR
    sqlite(unversioned, "PRAGMA user_version=0")

    for url in [damaged, badFormat, unversioned] {
        let index = try SearchIndex(url: url)
        #expect(try index.search(query: "persist").isEmpty)
        try index.upsert(notebookID: UUID(), pageID: UUID(), source: .typed, words: words("fresh"), hash: "h")
        #expect(try index.search(query: "fresh").count == 1)
    }
}

/// Overwrites everything after the first page of `search.sqlite`: it still opens, and fails on the first real read.
/// Works under an open index too: the write and checkpoint before it make that connection drop its page cache.
private func damageDeepInSearchFile(_ root: URL) throws {
    let url = root.appending(path: "search.sqlite")
    sqlite(url, "INSERT INTO terms VALUES ('\(UUID().uuidString)', 1); PRAGMA wal_checkpoint(TRUNCATE)")
    let size = try Data(contentsOf: url).count
    try overwrite(url, at: 4096, Data(repeating: 0xFF, count: size - 4096))
}

/// Two saved notebooks, "alpha" and "beta", each with that word on its one page.
@MainActor
private func twoNotebooks() throws -> (store: LibraryStore, docs: [NotebookDocument]) {
    let store = try freshStore()
    let docs = try ["alpha", "beta"].map { word in
        let doc = try store.newNotebook("Notebook").doc
        try doc.type(word)
        return doc
    }
    return (store, docs)
}

/// Damage past the first page isn't noticed on open, so every launch used to fail the same way.
@MainActor
@Test func aLaunchPassRebuildsADeeplyDamagedSearchFile() async throws {
    let (store, _) = try twoNotebooks(), root = store.rootURL
    #expect(try await fillSearchFile(store) == 2)
    try damageDeepInSearchFile(root)
    #expect(throws: SearchIndexError.self) { try SearchIndex(rootURL: root).search(query: "alpha") }

    let worker = SearchWorker()
    #expect(try await store.index(with: worker))
    for word in ["alpha", "beta"] { #expect(try await worker.count(word) == 1, "\(word)") }
    #expect(try await !store.index(with: worker), "nothing left to do")
}

/// SQLITE_ERROR counts as damage only while opening. Later it is an ordinary SQL error, and the file stays.
@MainActor
@Test func anSQLErrorDuringAPassKeepsTheSearchFile() async throws {
    let (store, docs) = try twoNotebooks(), root = store.rootURL
    let worker = SearchWorker()
    try await store.index(with: worker)
    sqlite(root.appending(path: "search.sqlite"), "DROP TABLE checkpoints")
    try docs[0].type("gamma")
    let error = await #expect(throws: SearchIndexError.self) { try await store.index(with: worker) }
    #expect(error?.code == SQLITE_ERROR)
    #expect(try SearchIndex(rootURL: root).search(query: "beta").count == 1)
}

/// The worker already knows both notebooks when the file breaks. The rebuild must read both, not only the changed one,
/// and still remember a page it couldn't read.
@MainActor
@Test func aRebuildInTheMiddleOfASessionReadsEveryNotebookAgain() async throws {
    let (store, docs) = try twoNotebooks(), root = store.rootURL
    let worker = SearchWorker()
    try await store.index(with: worker)
    let index = try #require(worker.currentIndex())

    let beta = docs[1].notebook
    let page = try DamagedFile(Layout.pageFile(Layout.package(root, beta.id), beta.pages[0].id))
    try docs[0].type("gamma")
    try damageDeepInSearchFile(root)
    #expect(try await store.index(with: worker))
    #expect(worker.currentIndex() === index, "searches and Ask AI keep a working index")
    for word in ["alpha", "gamma"] { #expect(try await worker.count(word) == 1, "\(word)") }
    #expect(try await worker.count("beta") == 0)

    try page.repair()
    #expect(try await store.index(with: worker), "the page that failed is retried")
    #expect(try await worker.count("beta") == 1)
}

/// A file that breaks again during the rebuild: the pass fails, and this worker doesn't rebuild over and over.
@MainActor
@Test func aSearchFileThatKeepsBreakingIsRebuiltOnlyOnce() async throws {
    let (store, _) = try twoNotebooks(), root = store.rootURL, summaries = store.notebooks
    let worker = SearchWorker(), starts = ProgressLog()
    for _ in 0..<3 {
        let error = await #expect(throws: SearchIndexError.self) {
            // Every pass that gets as far as reading pages reports 0 first.
            try await worker.reconcile(root: root, summaries: summaries) { done, total in
                if done == 0 {
                    starts.append(done, total)
                    try? damageDeepInSearchFile(root)
                }
            }
        }
        #expect(error?.meansUnusableFile == true)
    }
    #expect(starts.values == [[0, 2], [0, 2]], "the first pass and one rebuild")

    // The next launch starts over.
    let relaunched = SearchWorker()
    try await store.index(with: relaunched)
    #expect(try await relaunched.count("alpha") == 1)
}

/// The app asks on every library change; `IndexingGate` says which ones start a pass.
@MainActor
@Test func aFailedIndexingPassIsRetriedWithoutANotebookChange() throws {
    let (store, _) = try twoNotebooks()
    var summaries = store.notebooks, gate = IndexingGate()
    func starts(immediately: Bool = false) -> Bool { gate.startPass(for: summaries, immediately: immediately) }
    #expect(starts())
    #expect(!starts(), "a running pass isn't restarted")
    gate.passEnded(failed: false)
    summaries[0].lastOpenedAt = .now
    #expect(!starts(), "opening a notebook changes nothing to index")
    #expect(starts(immediately: true))

    gate.passEnded(failed: true)
    #expect(starts(), "nothing changed, but the last pass failed")
    #expect(!starts(), "one retry at a time")
    gate.passEnded(failed: false)
    #expect(!starts())

    summaries[0].title = "Renamed"
    #expect(starts())
    summaries.removeLast()
    #expect(starts(), "a change during a pass starts a new one")
}

// MARK: Typed text and indexer

@Test func typedWordsWrapInsideTheFrame() {
    let t = TextElement(frame: CGRect(x: 100, y: 200, width: 60, height: 100), text: "aaaa bbbb cccc\nddd", fontSize: 10)
    let w = t.searchWords
    #expect(w.map(\.text) == ["aaaa", "bbbb", "cccc", "ddd"])
    // "aaaa bbbb" fits in 60 pt, "cccc" wraps, the newline starts another line.
    #expect(w[0].rect.minX == 100 && w[1].rect.minX > w[0].rect.maxX && w[2].rect.minX == 100 && w[3].rect.minX == 100)
    #expect(w[0].rect.minY == w[1].rect.minY && w[2].rect.minY > w[1].rect.midY && w[3].rect.minY > w[2].rect.midY)
    #expect(w.allSatisfy { t.frame.contains($0.rect) })
}

/// THE-111: the mark sits on the word. Each word is drawn alone (the others in white) and its ink must fill its box.
@Test(arguments: [
    TextElement(frame: CGRect(x: 10, y: 20, width: 380, height: 40), text: "Cell walls keep plant cells firm.", fontSize: 22),
    TextElement(frame: CGRect(x: 30, y: 12, width: 130, height: 20), text: "iii WWW illicit\n\n  MMMM wraps here, \tand 𐐷𐐷 naïve there", fontSize: 15),
    TextElement(frame: CGRect(x: 40, y: 30, width: 300, height: 150), text: "small HUGE after centred words to the right", fontSize: 14, runs: [
        TextRun(start: 0, length: 6, align: .center), TextRun(start: 6, length: 4, bold: true, fontSize: 40, align: .center),
        TextRun(start: 10, length: 33, italic: true, align: .center)]),
    TextElement(frame: CGRect(x: 5, y: 5, width: 200, height: 60), text: "right aligned\nsecond", fontSize: 18, runs: [TextRun(start: 0, length: 20, align: .right)]),
    TextElement(frame: CGRect(x: 10, y: 10, width: 300, height: 40), text: "abc שלום עולם def", fontSize: 20),
    TextElement(frame: CGRect(x: 10, y: 10, width: 300, height: 40), text: "abc שלום def", fontSize: 20),
    TextElement(frame: CGRect(x: 10, y: 10, width: 300, height: 40), text: "مرحبا iPad بك", fontSize: 20),
]) func typedWordBoxesLandWhereTheWordIsDrawn(_ text: TextElement) throws {
    let page = PageInfo(size: PageSize(width: 400, height: 240), paper: .blank)
    let words = text.searchWords
    #expect(words.map(\.text) == text.text.split(whereSeparator: \.isWhitespace).map(String.init))
    var start = text.text.startIndex
    for word in words {
        let range = try #require(text.text.range(of: word.text, range: start..<text.text.endIndex))
        start = range.upperBound
        let r = NSRange(range, in: text.text)
        var only = text
        only.color = ColorRGBA(r: 255, g: 255, b: 255)
        // The word's own run, or the piece of a longer run it lies in.
        only.runs = TextRun.normalized(text.runs.flatMap { run -> [TextRun] in
            let end = run.start + run.length
            guard run.start < NSMaxRange(r), end > r.location else { return [run] }
            var before = run, middle = run, after = run
            before.length = r.location - run.start
            middle.start = r.location; middle.length = r.length; middle.color = .black
            after.start = NSMaxRange(r); after.length = end - after.start
            return [before, middle, after].filter { $0.length > 0 }
        } + (text.runs.contains { $0.start < NSMaxRange(r) && $0.start + $0.length > r.location } ? []
             : [TextRun(start: r.location, length: r.length, color: .black)]), length: text.text.utf16.count)
        let image = try #require(PageRenderer.thumbnail(page: page, content: PageContent(pageID: page.id, elements: [.text(only)]), maxPixelSize: 800))
        let ink = try #require(darkBounds(image), "\(word.text) isn't drawn")
        #expect(word.rect.insetBy(dx: -1.5, dy: -1.5).contains(ink), "\(word.text): \(word.rect) misses \(ink)")
        #expect(word.rect.width - ink.width < CGFloat(text.fontSize) * 0.4, "\(word.text): \(word.rect) is wider than \(ink)")
    }
}

/// A small word beside a big one keeps a box of its own height, so a highlighter over it still finds it.
@Test func aSmallWordBesideABigOneHasItsOwnHeight() {
    let t = TextElement(frame: CGRect(x: 0, y: 0, width: 300, height: 60), text: "small HUGE", fontSize: 14, runs: [TextRun(start: 6, length: 4, fontSize: 40)])
    let w = t.searchWords.map(\.rect)
    #expect(w[0].height < 20 && w[1].height > 40)
    #expect(abs((w[0].maxY - w[1].maxY)) < 10 && w[0].minY > w[1].minY + 20, "on the same baseline")
}

/// The box around everything darker than mid grey, in points of an image drawn at 2 pixels a point.
private func darkBounds(_ image: CGImage) -> CGRect? {
    guard let data = (image.dataProvider?.data as Data?) else { return nil }
    var x0 = Int.max, x1 = -1, y0 = Int.max, y1 = -1
    data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
        for y in 0..<image.height {
            for x in 0..<image.width where p[y * image.bytesPerRow + x * 4 + 1] < 128 {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            }
        }
    }
    return x1 < 0 ? nil : CGRect(x: CGFloat(x0) / 2, y: CGFloat(y0) / 2, width: CGFloat(x1 - x0 + 1) / 2, height: CGFloat(y1 - y0 + 1) / 2)
}

/// A word that is nowhere on the page (a box without width) is still found.
@Test func typedWordsWithoutALineAreStillFound() {
    let t = TextElement(frame: CGRect(x: 10, y: 10, width: 0, height: 0), text: "lost words", fontSize: 10)
    #expect(t.searchWords.map(\.text) == ["lost", "words"])
    #expect(t.searchWords.allSatisfy { $0.rect.minX.isFinite && $0.rect.width.isFinite })
}

/// Text is read again when its letters move, not when only its colour changes.
@Test func typedHashFollowsWhatMovesLetters() {
    let page = PageInfo()
    func hash(_ runs: [TextRun]) -> String? {
        SearchIndexer.hash(.typed, page: page, content: PageContent(pageID: page.id, elements: [
            .text(TextElement(frame: CGRect(x: 0, y: 0, width: 300, height: 50), text: "meeting notes", runs: runs))]))
    }
    let plain = hash([])
    #expect(hash([TextRun(start: 0, length: 7, bold: true)]) != plain)
    #expect(hash([TextRun(start: 0, length: 7, fontSize: 30)]) != plain)
    #expect(hash([TextRun(start: 0, length: 7, align: .center)]) != plain)
    #expect(hash([TextRun(start: 0, length: 7, underline: true, color: .inkRed, highlight: .highlighterYellow)]) == plain)
}

@Test func indexerSkipsUnchangedSourcesAndClearsEmptiedOnes() async throws {
    let indexer = SearchIndexer(index: try tempIndex())
    let nb = UUID(), page = PageInfo()
    var content = PageContent(pageID: page.id, elements: [.text(TextElement(frame: CGRect(x: 0, y: 0, width: 300, height: 50), text: "meeting notes"))])
    #expect(try await indexer.indexPage(notebookID: nb, page: page, content: content, pdfURL: nil).changed)
    #expect(try await !indexer.indexPage(notebookID: nb, page: page, content: content, pdfURL: nil).changed)
    #expect(try indexer.index.search(query: "meeting").first?.pageID == page.id)

    // A highlighter stroke has nothing for OCR to read, so nothing changes.
    content.elements.append(.stroke(Stroke(tool: .highlighter, color: .highlighterYellow, width: 10,
                                           points: [StrokePoint(x: 0, y: 0), StrokePoint(x: 50, y: 0)])))
    #expect(try await !indexer.indexPage(notebookID: nb, page: page, content: content, pdfURL: nil).changed)

    content.elements.removeFirst()
    #expect(try await indexer.indexPage(notebookID: nb, page: page, content: content, pdfURL: nil).changed)
    #expect(try indexer.index.search(query: "meeting").isEmpty)
    #expect(try indexer.index.hash(notebookID: nb, pageID: page.id, source: .typed) == nil)

    #expect(try indexer.indexTitle(notebookID: nb, title: "Biology 101"))
    #expect(try indexer.index.search(query: "bio").first?.source == .title)
    // An unchanged title reports no work, so opening a notebook can't count as an indexing pass (PR #47 review).
    #expect(try !indexer.indexTitle(notebookID: nb, title: "Biology 101"))
    #expect(try indexer.indexTitle(notebookID: nb, title: "Biology 102"))
}

/// A bookmark title is its own source: found (also by smart folders' text rule), renamed and cleared without
/// re-reading anything else on the page. Untitled bookmarks have no text.
@Test func bookmarkTitlesAreIndexedOnTheirOwn() async throws {
    let indexer = SearchIndexer(index: try tempIndex())
    let nb = UUID()
    var page = PageInfo()
    let content = PageContent(pageID: page.id, elements: [.text(TextElement(frame: CGRect(x: 0, y: 0, width: 300, height: 50), text: "meeting notes"))])
    func indexes() async throws -> Bool {
        try await indexer.indexPage(notebookID: nb, page: page, content: content, pdfURL: nil).changed
    }
    #expect(try await indexes())
    // Stand-in typed words under the real hash: if a bookmark change re-extracted typed text, they would vanish.
    let typedHash = try #require(try indexer.index.hash(notebookID: nb, pageID: page.id, source: .typed))
    try indexer.index.upsert(notebookID: nb, pageID: page.id, source: .typed, words: words("sentinel"), hash: typedHash)

    page.bookmark = ""          // bookmarked, untitled: nothing to index
    #expect(try await !indexes())
    page.bookmark = "   "
    #expect(try await !indexes())
    #expect(try indexer.index.hash(notebookID: nb, pageID: page.id, source: .bookmark) == nil)

    page.bookmark = "Quarterly budget"
    #expect(try await indexes())
    #expect(try await !indexes())   // unchanged: skipped
    let hit = try #require(try indexer.index.search(query: "budget", notebookID: nb).first)
    #expect(hit.pageID == page.id && hit.source == .bookmark && hit.matchRects.isEmpty)
    #expect(String(hit.snippet.characters) == "Quarterly budget")
    #expect(try indexer.index.matchingPages(query: "quarterly") == [nb: [page.id]])
    #expect(try indexer.index.search(query: "sentinel").count == 1)

    page.bookmark = "Annual plan"   // renamed
    #expect(try await indexes())
    #expect(try indexer.index.search(query: "budget").isEmpty)
    #expect(try indexer.index.search(query: "annual").compactMap(\.pageID) == [page.id])

    page.bookmark = nil             // cleared
    #expect(try await indexes())
    #expect(try indexer.index.search(query: "annual").isEmpty)
    #expect(try indexer.index.hash(notebookID: nb, pageID: page.id, source: .bookmark) == nil)
    #expect(try indexer.index.search(query: "sentinel").count == 1)   // typed text was never re-read

    // No other source's fingerprint depends on the bookmark, so OCR never re-runs for one.
    var marked = page
    marked.bookmark = "Chapter 3"
    let ink = PageContent(pageID: page.id, elements: [inkStroke(4)])
    for source in [SearchSource.typed, .handwriting, .pdf] {
        #expect(SearchIndexer.hash(source, page: marked, content: ink) == SearchIndexer.hash(source, page: page, content: ink))
        #expect(SearchIndexer.hash(source, page: marked, content: content) == SearchIndexer.hash(source, page: page, content: content))
    }
}

extension SearchIndexer {
    /// One launch pass over `summaries` with this indexer. Returns how many pages it read.
    @discardableResult
    func reindexAll(rootURL: URL, _ summaries: [NotebookSummary],
                    progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async throws -> Int {
        let worker = SearchWorker(self)
        _ = try await worker.reconcile(root: rootURL, summaries: summaries, progress: progress)
        return await worker.pagesRead
    }

    @MainActor @discardableResult
    func reindexAll(_ store: LibraryStore, progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async throws -> Int {
        try await reindexAll(rootURL: store.rootURL, store.notebooks, progress: progress)
    }
}

@MainActor
@Test func reindexAllFollowsTheLibraryAndIsCancellable() async throws {
    let store = try freshStore(), root = store.rootURL
    let keep = try store.createNotebook(title: "Chemistry", coverColor: .black)
    let gone = try store.createNotebook(title: "Physics", coverColor: .black)
    for summary in [keep, gone] {
        let doc = try store.openNotebook(summary.id)
        for i in 0..<3 {
            let page = try doc.addPage()
            try doc.apply(.add([typedText("\(summary.title) page\(i)")]), to: page.id)
        }
        try doc.save()
    }
    let indexer = SearchIndexer(index: try SearchIndex(rootURL: root))
    let calls = ProgressLog()
    try await indexer.reindexAll(store) { calls.append($0, $1) }
    #expect(calls.values.last == [8, 8]) // each notebook starts with one empty page
    #expect(try indexer.index.search(query: "physics").count == 4) // title + 3 pages

    try store.trashNotebook(gone.id)
    let doc = try store.openNotebook(keep.id)
    try doc.removePage(doc.notebook.pages[1].id)
    try doc.save()
    try await indexer.reindexAll(store)
    #expect(try indexer.index.search(query: "physics").isEmpty)
    #expect(try indexer.index.search(query: "page0").isEmpty)
    #expect(try indexer.index.search(query: "page1").count == 1)

    let kept = store.notebooks
    let task = Task { try await indexer.reindexAll(rootURL: root, kept) { done, _ in if done == 1 { withUnsafeCurrentTask { $0?.cancel() } } } }
    await #expect(throws: CancellationError.self) { try await task.value }
}

/// Each notebook.json is read when its turn comes, never all up front.
@MainActor
@Test func reindexAllReadsOneNotebookAtATime() async throws {
    let (store, docs) = try twoNotebooks(), root = store.rootURL
    let first = docs[0].notebook.id, second = Layout.package(root, docs[1].notebook.id), calls = ProgressLog()
    let indexer = SearchIndexer(index: try SearchIndex(rootURL: root))
    let summaries = [first, docs[1].notebook.id].compactMap { id in store.notebooks.first { $0.id == id } }
    try await indexer.reindexAll(rootURL: root, summaries) { done, total in
        calls.append(done, total)
        guard done == 1, var notebook = try? Layout.readNotebook(second) else { return }
        // The first notebook is done. A save lands on the second, with a page the library didn't count yet.
        notebook.title = "Renamed"
        notebook.addPage()
        try? Layout.write(notebook, to: Layout.notebookFile(second))
    }
    #expect(try indexer.index.search(query: "renamed").count == 1, "the second notebook was read after the first was done")
    #expect(calls.values == [[0, 2], [1, 2], [2, 3], [3, 3]], "the total follows what was read")
}

/// A pass over many notebooks without pages to read still stops when a newer one replaces it.
@MainActor
@Test func aCancelledLaunchPassStopsBeforeTheNextNotebook() async throws {
    let (store, _) = try twoNotebooks(), root = store.rootURL
    let indexer = SearchIndexer(index: try SearchIndex(rootURL: root)), summaries = store.notebooks
    let task = Task { try await indexer.reindexAll(rootURL: root, summaries) { _, _ in withUnsafeCurrentTask { $0?.cancel() } } }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try indexer.index.indexedNotebookIDs().isEmpty)
}

@MainActor
@Test func reconcileSkipsADamagedPageAndRetriesIt() async throws {
    let store = try freshStore(), root = store.rootURL
    let bad = try store.newNotebook("Broken").doc
    let good = try store.newNotebook("Healthy").doc
    let badPage = bad.notebook.pages[0].id
    // The damaged notebook goes first, so a pass that stopped there would never reach the other.
    func summaries() -> [NotebookSummary] {
        [bad, good].compactMap { doc in store.notebooks.first { $0.id == doc.notebook.id } }
    }
    try bad.type("alpha")
    let worker = SearchWorker()
    try await store.index(with: worker, summaries())

    try bad.type("gamma")
    let tag = try store.createTag(name: "urgent")
    try store.setPageTags(notebookID: bad.notebook.id, pageID: badPage, [tag.id])
    try good.type("beta")
    let file = try DamagedFile(Layout.pageFile(Layout.package(root, bad.notebook.id), badPage))

    try await store.index(with: worker, summaries())
    #expect(try await worker.count("beta") == 1)
    #expect(try await worker.count("gamma") == 0)

    // Repaired: the same summaries are enough to read the page again.
    try file.repair()
    try await store.index(with: worker, summaries())
    #expect(try await worker.count("gamma") == 1)
}

@MainActor
@Test func aPageUnreadableAtLaunchIsRetried() async throws {
    let store = try freshStore(), root = store.rootURL
    let doc = try store.newNotebook("Broken").doc
    let bad = doc.notebook.pages[0].id, good = try doc.addPage().id
    for (page, text) in [(bad, "alpha"), (good, "beta")] {
        try doc.type(text, on: page)
    }
    let file = try DamagedFile(Layout.pageFile(Layout.package(root, doc.notebook.id), bad))

    let worker = SearchWorker()
    try await store.index(with: worker)
    #expect(try await worker.count("beta") == 1)
    #expect(try await worker.count("alpha") == 0)
    #expect(await worker.retryWait == .seconds(60))
    // Still damaged: it stays pending, and is tried less and less often.
    var waits: [Duration?] = []
    for _ in 0..<7 {
        try await store.index(with: worker)
        waits.append(await worker.retryWait)
    }
    #expect(waits == [120, 240, 480, 960, 1920, 3600, 3600].map { .seconds($0) })

    // Repaired, with the same summaries and page info.
    try file.repair()
    #expect(try await store.index(with: worker))
    #expect(await worker.retryWait == nil)
    #expect(try await worker.count("alpha") == 1)
    #expect(try await !store.index(with: worker), "nothing left to retry")
}

/// The launch pass can't read a page or a whole notebook that an earlier launch did, and no notebook changed since: both
/// are still tried again.
@MainActor
@Test(arguments: [false, true]) func whatALaterLaunchCantReadIsRetried(wholeNotebook: Bool) async throws {
    let store = try freshStore(), root = store.rootURL
    let (doc, page) = try store.newNotebook("Broken")
    _ = try doc.addPage()
    try doc.type("alpha")
    var worker = SearchWorker()
    try await store.index(with: worker)
    try doc.type("beta")
    try await store.index(with: worker)
    #expect(await worker.retryWait == nil)

    let package = Layout.package(root, doc.notebook.id)
    let file = try DamagedFile(wholeNotebook ? Layout.notebookFile(package) : Layout.pageFile(package, page))
    worker = SearchWorker()
    try await store.index(with: worker)
    #expect(await worker.retryWait == .seconds(60))

    try file.repair()
    try await store.index(with: worker)
    #expect(await worker.retryWait == nil)
    #expect(try await worker.count("beta") == 1)
    worker = SearchWorker()
    try await store.index(with: worker)
    #expect(await worker.retryWait == nil, "nothing is wrong any more")
}

/// A relaunch, a full pass in which no notebook changed, then a deleted page: its words leave the index.
@MainActor
@Test func aPageDeletedAfterARelaunchLeavesSearch() async throws {
    let root = testTempURL("MarginSearchTests")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = LibraryStore(rootURL: root)
    try store.load()
    let doc = try store.openNotebook(try store.createNotebook(title: "Two pages", coverColor: .black).id)
    let page = try doc.addPage().id
    try doc.apply(.add([.text(TextElement(frame: CGRect(x: 0, y: 0, width: 400, height: 40), text: "alpha"))]), to: page)
    try doc.save()
    var worker = SearchWorker()
    _ = try await worker.reconcile(root: root, summaries: store.notebooks) { _, _ in }
    worker = SearchWorker()
    _ = try await worker.reconcile(root: root, summaries: store.notebooks) { _, _ in }
    #expect(try await worker.search("alpha", notebookID: nil).count == 1)

    try doc.removePage(page)
    try doc.save()
    _ = try await worker.reconcile(root: root, summaries: store.notebooks) { _, _ in }
    #expect(try await worker.search("alpha", notebookID: nil).isEmpty)
}

/// notebook.json unreadable when the launch pass gets to it, readable again when the same pass goes over the
/// summaries: none of its pages were indexed, so none may count as done.
@MainActor
@Test func aNotebookThatComesBackDuringTheLaunchPassIsRetried() async throws {
    let store = try freshStore(), root = store.rootURL
    let doc = try store.newNotebook("Late").doc
    try doc.type("alpha")
    let file = try DamagedFile(Layout.notebookFile(Layout.package(root, doc.notebook.id)), with: nil)

    let worker = SearchWorker(), summaries = store.notebooks, calls = ProgressLog()
    // The first progress call comes before any notebook.json is read, the second once this one was skipped.
    _ = try await worker.reconcile(root: root, summaries: summaries) { done, total in
        calls.append(done, total)
        if calls.values.count == 2 { try? file.repair() }
    }
    #expect(calls.values == [[0, 1], [0, 0]])
    #expect(try await worker.count("alpha") == 0)
    try await store.index(with: worker)
    #expect(try await worker.count("alpha") == 1)
}

@MainActor
@Test func launchCheckpointRereadsOnlyChangedPages() async throws {
    let store = try freshStore(), root = store.rootURL
    let doc = try store.newNotebook("Botany").doc
    for i in 0..<4 {
        let page = i == 0 ? doc.notebook.pages[0] : try doc.addPage()
        try doc.apply(.add([typedText("leaf\(i)")]), to: page.id)
    }
    let empty = try doc.addPage() // no page file: stamped "none"
    try doc.save()
    var indexer = SearchIndexer(index: try SearchIndex(rootURL: root))
    #expect(try await indexer.reindexAll(store) == 5) // no checkpoints yet
    #expect(try await indexer.reindexAll(store) == 0)
    // A relaunch opens the file again; the checkpoints are in it.
    indexer = SearchIndexer(index: try SearchIndex(rootURL: root))
    #expect(try await indexer.reindexAll(store) == 0)

    try doc.apply(.add([typedText("photosynthesis", y: 50)]), to: doc.notebook.pages[2].id)
    try doc.save()
    #expect(try await indexer.reindexAll(store) == 1)
    #expect(try indexer.index.search(query: "photosynthesis").count == 1)
    #expect(try await indexer.reindexAll(store) == 0)

    // Writing a page's rows any other way drops its checkpoint, so the saved file is read again next launch.
    try indexer.index.upsert(notebookID: doc.notebook.id, pageID: doc.notebook.pages[1].id, source: .typed, words: [], hash: "unsaved")
    #expect(try await indexer.reindexAll(store) == 1)
    #expect(try indexer.index.search(query: "leaf1").count == 1)

    indexer.checkpointVersion = "bumped"
    #expect(try await indexer.reindexAll(store) == 5)
    #expect(try await indexer.reindexAll(store) == 0)

    // Garbage checkpoints are just mismatches: a full re-check, no error.
    sqlite(indexer.index.url, "UPDATE checkpoints SET stamp = x'00ff'")
    #expect(try await indexer.reindexAll(store) == 5)

    // A deleted empty page has no rows, only a checkpoint; that goes too.
    try doc.removePage(empty.id)
    try doc.save()
    #expect(try await indexer.reindexAll(store) == 0)
    #expect(try indexer.index.checkpoints(notebookID: doc.notebook.id).count == 4)
}

@MainActor
@Test func launchCheckpointsAreFlushedMidNotebook() async throws {
    let store = try freshStore(), root = store.rootURL
    let doc = try store.newNotebook("Long").doc
    for _ in 1..<60 { _ = try doc.addPage() }
    try doc.save()
    let indexer = SearchIndexer(index: try SearchIndex(rootURL: root))
    let seen = ProgressLog(), nb = doc.notebook.id
    try await indexer.reindexAll(store) { done, _ in
        if done == 50 { seen.append(done, (try? indexer.index.checkpoints(notebookID: nb).count) ?? -1) }
    }
    #expect(seen.values == [[50, 50]]) // stored before the notebook finished, so a killed pass keeps them
    #expect(try indexer.index.checkpoints(notebookID: nb).count == 60)
}

/// A bookmark lives in notebook.json, not the page file, so the launch checkpoint includes it: a bookmark set,
/// renamed or cleared on a closed notebook (or synced in) is read on the next pass, and other pages are not.
@MainActor
@Test func launchCheckpointFollowsBookmarks() async throws {
    let store = try freshStore(), root = store.rootURL
    let doc = try store.newNotebook("Open").doc
    for i in 0..<3 {
        let page = i == 0 ? doc.notebook.pages[0] : try doc.addPage()
        try doc.apply(.add([typedText("cell\(i)")]), to: page.id)
    }
    try doc.save()
    let closed = try store.createNotebook(title: "Closed", coverColor: .black)   // never opened
    let page = try #require(closed.firstPageID)
    let indexer = SearchIndexer(index: try SearchIndex(rootURL: root))
    #expect(try await indexer.reindexAll(store) == 4)

    try store.setBookmark(notebookID: closed.id, pageID: page, "Mitochondria summary")
    #expect(try await indexer.reindexAll(store) == 1)   // only the bookmarked page
    let hit = try #require(try indexer.index.search(query: "mitochondria").first)
    #expect(hit.notebookID == closed.id && hit.pageID == page && hit.source == .bookmark && hit.matchRects.isEmpty)
    #expect(try indexer.index.search(query: "mito", notebookID: closed.id).count == 1)   // in-notebook search
    #expect(try indexer.index.search(query: "mito", notebookID: doc.notebook.id).isEmpty)

    try store.setBookmark(notebookID: closed.id, pageID: page, "Ribosomes")   // renamed
    #expect(try await indexer.reindexAll(store) == 1)
    #expect(try indexer.index.search(query: "mitochondria").isEmpty)
    #expect(try indexer.index.search(query: "ribosomes").compactMap(\.pageID) == [page])

    try store.setBookmark(notebookID: closed.id, pageID: page, "")   // untitled: no text
    #expect(try await indexer.reindexAll(store) == 1)
    #expect(try indexer.index.search(query: "ribosomes").isEmpty)
    #expect(try indexer.index.hash(notebookID: closed.id, pageID: page, source: .bookmark) == nil)
    try store.setBookmark(notebookID: closed.id, pageID: page, nil)
    #expect(try await indexer.reindexAll(store) == 1)
    #expect(try await indexer.reindexAll(store) == 0)

    // From an editor: the save rewrites only notebook.json, and the next pass still picks the title up.
    let third = doc.notebook.pages[2].id
    try doc.setBookmark("Glossary", forPage: third)
    try doc.save()
    #expect(try await indexer.reindexAll(store) == 1)
    #expect(try indexer.index.search(query: "glossary").compactMap(\.pageID) == [third])
}

@Test func checkpointsOfASharedPageIDStayPerNotebook() throws {
    let index = try tempIndex()
    let a = UUID(), b = UUID(), page = UUID()
    try index.setCheckpoints(notebookID: a, [page: "a"])
    try index.setCheckpoints(notebookID: b, [page: "b"])
    #expect(try index.checkpoints(notebookID: a) == [page: "a"])
    try index.upsert(notebookID: a, pageID: page, source: .typed, words: words("x"), hash: "h")
    #expect(try index.checkpoints(notebookID: a).isEmpty)
    #expect(try index.checkpoints(notebookID: b) == [page: "b"])
}

@Test func anOlderSchemaIsDroppedAndRebuilt() throws {
    let root = testTempURL("MarginSearchTests")
    let nb = UUID(), page = UUID()
    do {
        let index = try SearchIndex(rootURL: root)
        try index.upsert(notebookID: nb, pageID: page, source: .handwriting, words: words("old ocr result"), hash: "h")
    }
    // Back to schema 2: `entries` without `alt`, no `terms`.
    sqlite(root.appending(path: "search.sqlite"), """
        DROP TABLE terms;
        CREATE VIRTUAL TABLE old_entries USING fts5(text, tokenize='unicode61 remove_diacritics 2', prefix='2 3');
        INSERT INTO old_entries(rowid, text) SELECT rowid, text FROM entries;
        DROP TABLE entries;
        ALTER TABLE old_entries RENAME TO entries;
        PRAGMA user_version=2;
        """)

    let index = try SearchIndex(rootURL: root)
    #expect(try index.search(query: "old").isEmpty) // a cache: the indexer fills it again
    try index.upsert(notebookID: nb, pageID: page, source: .handwriting, words: [
        IndexedWord(text: "mealy", rect: CGRect(x: 1, y: 2, width: 3, height: 4), alternates: ["agenda"]),
    ], hash: "h2")
    #expect(try index.search(query: "agenda").first?.matchRects == [CGRect(x: 1, y: 2, width: 3, height: 4)])
}

// MARK: Similar matches (ADR-026)

@Test func similarWordDistances() {
    #expect(SimilarWords.distance("meeting", "meating") == 1) // e/a, a common OCR confusion
    #expect(SimilarWords.distance("quote", "guote") == 1) // q/g
    #expect(SimilarWords.distance("review", "reviou") == 3) // e/o plus w→u: within 5–6 letters' limit
    #expect(SimilarWords.distance("modern", "modem") == 1) // rn read as m
    #expect(SimilarWords.distance("clear", "dear") == 1) // cl read as d
    #expect(SimilarWords.distance("form", "from") == 2) // swapped neighbours: one edit
    #expect(SimilarWords.distance("meeting", "melting") == 2)
    #expect(SimilarWords.distance("Café", "cafe") == 0)
    #expect(SimilarWords.distance("cart", "cards") == nil) // 4 letters: one edit at most
    #expect(SimilarWords.distance("budget", "banana") == nil)
    #expect(SimilarWords.distance("meeting", "mee") == nil)
}

@Test func similarMatchFindsAnOCRSlipAtItsWord() throws {
    let index = try tempIndex()
    let nb = UUID(), page = UUID()
    try index.upsert(notebookID: nb, pageID: page, source: .handwriting, words: words("notes from the meating today", y: 40), hash: "h")
    #expect(try index.search(query: "meeting", matching: .exact).isEmpty)
    let hit = try #require(try index.search(query: "meeting").first)
    #expect(hit.pageID == page && hit.source == .handwriting && hit.isSimilar)
    #expect(hit.matchRects == [CGRect(x: 30, y: 40, width: 8, height: 12)]) // the jump lands on "meating"
    let bold = hit.snippet.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.map { String(hit.snippet[$0.range].characters) }
    #expect(bold == ["meating"])
    // Unquoted words may each be a slip; the rects point at both.
    let both = try #require(try index.search(query: "nates Meeting").first)
    #expect(both.isSimilar && both.matchRects.map(\.minX) == [0, 30])
}

@Test func typedTextIsNeverMatchedLoosely() throws {
    let index = try tempIndex()
    let nb = UUID(), typed = UUID(), pdf = UUID()
    try index.upsert(notebookID: nb, pageID: typed, source: .typed, words: words("budqet review"), hash: "t")
    try index.upsert(notebookID: nb, pageID: pdf, source: .pdf, words: words("budqet review"), hash: "p")
    let hits = try index.search(query: "budget")
    #expect(hits.map(\.pageID) == [pdf]) // PDF text comes from OCR, so it may hold slips; typed text never does
    #expect(hits.first?.source == .pdf && hits.first?.isSimilar == true)
    #expect(try index.matchingPages(query: "budget").isEmpty) // smart folders stay exact
}

@Test func shortWordsAreNeverMatchedLoosely() throws {
    let index = try tempIndex()
    let nb = UUID(), page = UUID()
    try index.upsert(notebookID: nb, pageID: page, source: .handwriting, words: words("cot dag meat"), hash: "h")
    #expect(try index.search(query: "cat").isEmpty) // 3 letters: as typed only
    #expect(try index.search(query: "dog").isEmpty)
    #expect(try index.search(query: "meet").first?.isSimilar == true) // 4 letters: one edit
    #expect(try index.search(query: "melts").isEmpty) // two edits are too many for 5 letters
}

@Test func exactHitsComeBeforeSimilarOnes() throws {
    let index = try tempIndex()
    let nb = UUID(), slip = UUID(), typed = UUID(), written = UUID()
    // The slip is a page's only word, so bm25 alone would rank it first.
    try index.upsert(notebookID: nb, pageID: slip, source: .handwriting, words: words("meating"), hash: "a")
    try index.upsert(notebookID: nb, pageID: typed, source: .typed, words: words("weekly meeting notes and more words here"), hash: "b")
    try index.upsert(notebookID: nb, pageID: written, source: .handwriting, words: words("the meeting was long and had many words"), hash: "c")
    let hits = try index.search(query: "meeting")
    #expect(hits.count == 3)
    #expect(Set(hits.prefix(2).map(\.pageID)) == [typed, written] && hits.prefix(2).allSatisfy { !$0.isSimilar })
    #expect(hits.last?.pageID == slip && hits.last?.isSimilar == true)
    // Similar hits only fill what exact hits leave.
    #expect(try index.search(query: "meeting", limit: 2).allSatisfy { !$0.isSimilar })
}

@Test func quotedPhrasesStayExact() throws {
    let index = try tempIndex()
    try index.upsert(notebookID: UUID(), pageID: UUID(), source: .handwriting, words: words("red meating room"), hash: "h")
    #expect(try index.search(query: "\"red meeting\"").isEmpty)
    let hit = try #require(try index.search(query: "red meeting").first)
    #expect(hit.isSimilar && hit.matchRects.map(\.minX) == [0, 10])
}

@Test func alternatesAreSearchableButNeverShown() throws {
    let index = try tempIndex()
    let nb = UUID(), page = UUID()
    let first = CGRect(x: 20, y: 30, width: 50, height: 20), second = CGRect(x: 80, y: 30, width: 40, height: 20)
    try index.upsert(notebookID: nb, pageID: page, source: .handwriting, words: [
        IndexedWord(text: "mealy", rect: first, alternates: ["meeting", "me eting", "mealy"]),
        IndexedWord(text: "notes", rect: second),
    ], hash: "h")
    // Found through the alternate, at the word's box, and shown as what was read.
    let hit = try #require(try index.search(query: "meeting", matching: .alternates).first)
    #expect(hit.isSimilar && hit.matchRects == [first])
    #expect(String(hit.snippet.characters) == "mealy notes")
    let bold = hit.snippet.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.map { String(hit.snippet[$0.range].characters) }
    #expect(bold == ["mealy"])
    #expect(try index.search(query: "meeting").first?.matchRects == [first])
    #expect(try index.search(query: "meeting", matching: .exact).isEmpty)
    // A space in an alternate doesn't shift the slots after it.
    #expect(try index.search(query: "notes").first?.matchRects == [second])
    #expect(try index.search(query: "notes").first.map { String($0.snippet.characters) } == "mealy notes")
    // Page text (AI, spellcheck, cards, reflow) never sees alternates.
    let read = try #require(try index.words(notebookID: nb, pageID: page)[.handwriting])
    #expect(read.map(\.text) == ["mealy", "notes"] && read.allSatisfy { $0.alternates.isEmpty })
    #expect(try index.matchingPages(query: "meeting").isEmpty)

    // Typed text has no alternates: any passed in are dropped.
    try index.upsert(notebookID: nb, pageID: UUID(), source: .typed, words: [IndexedWord(text: "alpha", rect: first, alternates: ["omega"])], hash: "t")
    #expect(try index.search(query: "omega").isEmpty)
}

@Test func similarTermsFollowTheRows() throws {
    let index = try tempIndex()
    let nb = UUID(), p1 = UUID(), p2 = UUID()
    try index.upsert(notebookID: nb, pageID: p1, source: .handwriting, words: words("meating"), hash: "a")
    try index.upsert(notebookID: nb, pageID: p2, source: .handwriting, words: words("meating agenda"), hash: "b")
    try index.upsert(notebookID: nb, pageID: p2, source: .typed, words: words("typed words"), hash: "t")
    #expect(termsInFile(index).count == 2) // meating, agenda; typed text has none
    try index.remove(pageID: p2)
    #expect(termsInFile(index).count == 1)
    #expect(try index.search(query: "meeting").map(\.pageID) == [p1])
    // Replacing a page's words swaps its terms, in memory too.
    try index.upsert(notebookID: nb, pageID: p1, source: .handwriting, words: words("budqet"), hash: "c")
    #expect(try index.search(query: "meeting").isEmpty)
    #expect(try index.search(query: "budget").first?.isSimilar == true)
    // A new process loads the terms from the file.
    let reopened = try SearchIndex(url: index.url)
    #expect(try reopened.search(query: "budget").map(\.pageID) == [p1])
    try reopened.remove(notebookID: nb)
    #expect(termsInFile(reopened).count == 0)
}

/// Random words over letters that take part in confusions, merges (rn, in, cl, vv, ii) and swaps, plus one
/// non-ASCII letter, so every kind of step in the distance table comes up.
private func randomScalars(_ rng: inout SplitMix64, length: ClosedRange<Int>) -> [UInt32] {
    let letters: [UInt32] = "aoecrnmildwuvgqé".unicodeScalars.map(\.value)
    let count = Int.random(in: length, using: &rng)
    var out: [UInt32] = []
    for _ in 0..<count { out.append(letters[Int.random(in: 0..<letters.count, using: &rng)]) }
    return out
}

private func scalarString(_ values: [UInt32]) -> String {
    String(String.UnicodeScalarView(values.compactMap { Unicode.Scalar($0) }))
}

@Test func similarTermsTrieAgreesWithBruteForce() {
    var rng = SplitMix64(seed: 26)
    var terms = SimilarTerms()
    var present: Set<[UInt32]> = []
    for round in 0..<3 {
        // Round 0 only inserts; later rounds also remove, which leaves dead branches in the trie.
        for _ in 0..<200 {
            let word = randomScalars(&rng, length: 1...10)
            if round == 0 || Bool.random(using: &rng) {
                terms.insert(scalarString(word))
                present.insert(word)
            } else {
                terms.remove(scalarString(word))
                present.remove(word)
            }
        }
        for word in present.prefix(20) {
            terms.remove(scalarString(word))
            present.remove(word)
        }
        #expect(terms.count == present.count)
        #expect(terms.allTerms() == present.map(scalarString).sorted())
        for _ in 0..<20 {
            let query = randomScalars(&rng, length: 1...10)
            for limit in 1...4 {
                let fast: [String] = terms.matches(query, limit: limit).map { "\($0.term):\($0.cost)" }.sorted()
                let slow: [String] = present.compactMap { term -> String? in
                    SimilarWords.distance(query, term, limit: limit).map { "\(term):\($0)" }
                }.sorted()
                #expect(fast == slow, "query \(query) limit \(limit)")
            }
        }
    }
    // Removing an absent word or a prefix of a present one changes nothing.
    let before = terms.count
    terms.remove("zzzz")
    if let some = present.first(where: { $0.count > 1 && !present.contains(Array($0.dropLast())) }) {
        terms.remove(scalarString(Array(some.dropLast())))
    }
    #expect(terms.count == before)
}

@Test func similarTermsSkipEmptyBranchesAndPrefixes() {
    var terms = SimilarTerms()
    for word in ["meating", "meetings", "melting", "modem"] { terms.insert(word) }
    // Closest first; "meetings" starts with the query, so the prefix match finds it already.
    #expect(terms.similar(to: "meeting") == ["meating", "melting"])
    #expect(terms.similar(to: "modern") == ["modem"]) // rn read as m
    terms.remove("meating")
    #expect(terms.similar(to: "meeting") == ["melting"])
    terms.insert("meating")
    #expect(terms.similar(to: "Meeting") == ["meating", "melting"])
    #expect(terms.similar(to: "mee").isEmpty) // under 4 letters
    #expect(terms.count == 4)
}

@Test func similarTermsLoadInTheBackground() throws {
    let index = try tempIndex()
    index.inlineTermLimit = 0 // any table counts as big
    let nb = UUID(), page = UUID()
    try index.upsert(notebookID: nb, pageID: page, source: .handwriting, words: words("notes from the meating today"), hash: "h")
    // The first search starts the load and doesn't wait for it: no similar words yet.
    #expect(try index.search(query: "meeting").isEmpty)
    // Writes while it loads reach the terms in memory too.
    var rng = SplitMix64(seed: 3)
    var pages: [UUID] = []
    for i in 0..<40 {
        let text = (0..<6).map { _ in scalarString(randomScalars(&rng, length: 3...8)) }.joined(separator: " ")
        let id = UUID()
        try index.upsert(notebookID: nb, pageID: id, source: .handwriting, words: words(text), hash: "\(i)")
        pages.append(id)
        if i % 3 == 0 { try index.remove(pageID: pages.removeFirst()) }
    }
    index.waitForSimilarTerms()
    #expect(index.terms.allTerms() == termsInFile(index))
    #expect(try index.search(query: "meeting").first?.isSimilar == true)
    try index.remove(pageID: page)
    #expect(index.terms.allTerms() == termsInFile(index))
    #expect(try index.search(query: "meeting").isEmpty)
}

@Test func similarHitsAreCapped() throws {
    let index = try tempIndex()
    let nb = UUID()
    for i in 0..<30 {
        try index.upsert(notebookID: nb, pageID: UUID(), source: .handwriting, words: words("the meating \(i)"), hash: "h")
    }
    #expect(try index.search(query: "meeting", limit: 100).count == SearchIndex.similarHitsAlone)
    // With an exact hit the word is read fine elsewhere, so fewer loose ones.
    try index.upsert(notebookID: nb, pageID: UUID(), source: .handwriting, words: words("the meeting"), hash: "h")
    let hits = try index.search(query: "meeting", limit: 100)
    #expect(hits.count == 1 + SearchIndex.similarHitsAfterExact)
    #expect(hits.first?.isSimilar == false && hits.dropFirst().allSatisfy(\.isSimilar))
}

@Test func otherReadingsLineUpWithTheirWords() {
    var line = [IndexedWord(text: "meating", rect: CGRect(x: 0, y: 0, width: 40, height: 10)),
                IndexedWord(text: "notes", rect: CGRect(x: 50, y: 0, width: 30, height: 10))]
    HandwritingRecognizer.addAlternates([IndexedWord(text: "Meeting", rect: CGRect(x: 1, y: 0, width: 38, height: 10)),
                                         IndexedWord(text: "Notes", rect: CGRect(x: 50, y: 0, width: 30, height: 10))], to: &line)
    #expect(line.map(\.alternates) == [["Meeting"], []])
    // A reading that splits the line into other words goes by horizontal overlap.
    HandwritingRecognizer.addAlternates([IndexedWord(text: "me", rect: CGRect(x: 0, y: 0, width: 12, height: 10)),
                                         IndexedWord(text: "ating", rect: CGRect(x: 14, y: 0, width: 26, height: 10)),
                                         IndexedWord(text: "notes", rect: CGRect(x: 50, y: 0, width: 30, height: 10))], to: &line)
    #expect(line.map(\.alternates) == [["Meeting", "me", "ating"], []])
}

// MARK: Vision

func helvetica(_ size: CGFloat) -> CTFont { CTFontCreateWithName("Helvetica" as CFString, size, nil) }

/// `text` as one Helvetica line.
func textLine(_ text: String, size: CGFloat) -> CTLine {
    CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): helvetica(size),
    ]))
}

/// Draws `text` at `origin` (page points, top-left origin, the baseline's left end) on a white page,
/// rendered at 2 pixels per point. Returns the image and each word's box in page points.
private func renderText(_ text: String, at origin: CGPoint, size: CGFloat, page: CGSize) -> (CGImage, [String: CGRect]) {
    let scale: CGFloat = 2
    let ctx = CGContext(data: nil, width: Int(page.width * scale), height: Int(page.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: page.width * scale, height: page.height * scale))
    ctx.scaleBy(x: scale, y: scale)
    ctx.textPosition = CGPoint(x: origin.x, y: page.height - origin.y) // y up
    let l = textLine(text, size: size)
    CTLineDraw(l, ctx)
    var boxes: [String: CGRect] = [:]
    let f = helvetica(size)
    var start = text.startIndex
    for word in text.split(separator: " ") {
        let r = text.range(of: word, range: start..<text.endIndex)!
        let a = CTLineGetOffsetForStringIndex(l, text.distance(from: text.startIndex, to: r.lowerBound), nil)
        let b = CTLineGetOffsetForStringIndex(l, text.distance(from: text.startIndex, to: r.upperBound), nil)
        boxes[String(word)] = CGRect(x: origin.x + a, y: origin.y - CTFontGetAscent(f), width: b - a, height: CTFontGetAscent(f) + CTFontGetDescent(f))
        start = r.upperBound
    }
    return (ctx.makeImage()!, boxes)
}

/// Vision can be missing or fail in some environments (no ML models); those tests skip instead of failing.
let visionAvailable: Bool = {
    let (image, _) = renderText("Margin", at: CGPoint(x: 10, y: 50), size: 40, page: CGSize(width: 200, height: 80))
    return (try? HandwritingRecognizer.recognizeNow(image, pageSize: PageSize(width: 200, height: 80)))?.isEmpty == false
}()

@Test(.enabled(if: visionAvailable, "Vision text recognition is unavailable here"))
func recognizedWordBoxesLandWhereTheTextWasDrawn() async throws {
    let page = PageSize(width: 400, height: 300)
    let (image, expected) = renderText("Quarterly budget review", at: CGPoint(x: 40, y: 180), size: 32, page: CGSize(width: 400, height: 300))
    let words = try await HandwritingRecognizer.recognize(image, pageSize: page)
    let byText = Dictionary(words.map { ($0.text.lowercased(), $0.rect) }, uniquingKeysWith: { a, _ in a })
    let budget = try #require(byText["budget"]), review = try #require(byText["review"])
    #expect(budget.intersects(expected["budget"]!))
    #expect(review.intersects(expected["review"]!))
    // Per-word boxes, not the whole line: neighbours don't overlap, and each is about as wide as its word.
    #expect(!budget.insetBy(dx: 2, dy: 2).intersects(review.insetBy(dx: 2, dy: 2)))
    #expect(budget.width < expected["budget"]!.width * 1.6)
}

@Test(.enabled(if: visionAvailable, "Vision text recognition is unavailable here"))
func handwrittenStrokesAreFoundWhereTheyWereWritten() async throws {
    let indexer = SearchIndexer(index: try tempIndex())
    let nb = UUID(), page = PageInfo(size: .a4, paper: .lined)
    let baseline = CGPoint(x: 80, y: 400)
    let content = PageContent(pageID: page.id, elements: tracedStrokes("garden party", size: 60, baseline: baseline))
    #expect(try await indexer.indexPage(notebookID: nb, page: page, content: content, pdfURL: nil).changed)

    let hit = try #require(try indexer.index.search(query: "garden").first)
    #expect(hit.pageID == page.id && hit.source == .handwriting)
    let rect = try #require(hit.matchRects.first)
    // "garden" spans roughly x 80...260 and sits just above the baseline at y 400.
    #expect(rect.minX > 60 && rect.minX < 110 && rect.maxX < 300)
    #expect(rect.minY > 330 && rect.minY < 400 && rect.maxY > 380 && rect.maxY < 430)
    #expect(try indexer.index.search(query: "\"garden party\"").count == 1)
}

@Test(.enabled(if: visionAvailable, "Vision text recognition is unavailable here"))
func cancelledOCRStopsPromptlyAndNeverWrites() async throws {
    // A dense page, so Vision .accurate runs long enough to cancel mid-run.
    let page = PageInfo(size: .a4)
    var elements: [CanvasElement] = []
    for i in 0..<16 { elements += tracedStrokes("the quick brown fox jumps over", size: 26, baseline: CGPoint(x: 30, y: 60 + CGFloat(i) * 46)) }
    let content = PageContent(pageID: page.id, elements: elements)
    let image = try #require(HandwritingRecognizer.inkImage(content.elements, size: page.size))
    let clock = ContinuousClock()
    _ = try await HandwritingRecognizer.recognize(image, pageSize: page.size) // warm up Vision
    let full = try await clock.measure { _ = try await HandwritingRecognizer.recognize(image, pageSize: page.size) }

    // Mid-run: cancel a quarter of the way in.
    let run = Task { try await HandwritingRecognizer.recognize(image, pageSize: page.size) }
    try await Task.sleep(for: max(full / 4, .milliseconds(10)))
    let start = clock.now
    run.cancel()
    await #expect(throws: CancellationError.self) { _ = try await run.value }
    let stop = clock.now - start
    print(String(format: "[bench] OCR cancel: full run %.0f ms, stopped %.0f ms after cancel", ms(full), ms(stop)))
    #expect(stop < full / 2, "cancel should interrupt Vision, not wait for it to finish")

    // Through the indexer: a cancelled pass writes nothing.
    let indexer = SearchIndexer(index: try tempIndex())
    let nb = UUID()
    let pass = Task { try await indexer.indexPage(notebookID: nb, page: page, content: content, pdfURL: nil) }
    try await Task.sleep(for: max(full / 4, .milliseconds(10)))
    pass.cancel()
    await #expect(throws: CancellationError.self) { _ = try await pass.value }
    #expect(try indexer.index.hash(notebookID: nb, pageID: page.id, source: .handwriting) == nil)
    #expect(try indexer.index.search(query: "quick").isEmpty)
}

@Test(.enabled(if: visionAvailable, "Vision text recognition is unavailable here"))
func pdfTextIsFoundOnceAndOnlyRereadWhenTheBackingChanges() async throws {
    let url = testTempURL("MarginSearchTests", suffix: ".pdf", isDirectory: false)
    try invoicePDF().write(to: url)

    let indexer = SearchIndexer(index: try tempIndex())
    let nb = UUID()
    let page = PageInfo(size: PageSize(width: 300, height: 200), pdfBacking: PDFPageRef(assetID: "asset", pageIndex: 0))
    let empty = PageContent(pageID: page.id)
    #expect(try await indexer.indexPage(notebookID: nb, page: page, content: empty, pdfURL: url).changed)
    let hit = try #require(try indexer.index.search(query: "invoice").first)
    #expect(hit.source == .pdf)
    let rect = try #require(hit.matchRects.first)
    #expect(rect.minX > 40 && rect.minX < 60 && rect.minY > 100 && rect.maxY < 150)
    // Ink on top doesn't re-read the PDF.
    #expect(try await !indexer.indexPage(notebookID: nb, page: page, content: empty, pdfURL: url).changed)
}

/// A 300x200 PDF page with "invoice total" drawn 50 pt from the left, baseline 60 pt from the bottom (140 from the top).
private func invoicePDF() -> Data {
    makePDF([Spec(media: CGRect(x: 0, y: 0, width: 300, height: 200))]) { ctx, _ in
        ctx.textPosition = CGPoint(x: 50, y: 60)
        CTLineDraw(textLine("invoice total", size: 24), ctx)
    }
}

@MainActor
@Test(.enabled(if: visionAvailable, "Vision text recognition is unavailable here"))
func pageWithMissingPDFAssetIsNotStampedAndIsRetried() async throws {
    let store = try freshStore(), root = store.rootURL
    let nb = try store.importPDF(data: invoicePDF(), title: "Bills").id
    let page = try #require(try Layout.readNotebook(Layout.package(root, nb)).pages.first)
    let asset = Layout.assetsDir(Layout.package(root, nb)).appending(path: try #require(page.pdfBacking).assetID)
    let aside = root.appending(path: "aside.pdf")
    try FileManager.default.moveItem(at: asset, to: aside)

    let indexer = SearchIndexer(index: try SearchIndex(rootURL: root))
    #expect(try await indexer.reindexAll(store) == 1)
    #expect(try indexer.index.checkpoints(notebookID: nb).isEmpty) // failed read: no stamp
    #expect(try indexer.index.hash(notebookID: nb, pageID: page.id, source: .pdf) == nil)

    // The asset arrives later (sync, restore); the page file is unchanged, yet the page is read again.
    try FileManager.default.moveItem(at: aside, to: asset)
    #expect(try await indexer.reindexAll(store) == 1)
    #expect(try indexer.index.search(query: "invoice").first?.pageID == page.id)
    #expect(try indexer.index.checkpoints(notebookID: nb).count == 1)
}

// MARK: Reusing OCR words

/// A notebook whose first page has four squiggles (the Batch5b reflow fixture's ink) and stand-in OCR words stored
/// under the page's real handwriting fingerprint, plus an empty second page. If Vision read the ink again, the
/// stand-ins would be replaced by whatever it reads (nothing, for squiggles).
@MainActor
private func squigglePage(_ root: URL) async throws -> (LibraryStore, NotebookDocument, SearchIndexer, [IndexedWord]) {
    let store = try freshStore(root)
    let doc = try store.newNotebook("Reflow").doc
    let page = doc.notebook.pages[0]
    let squiggles: [CanvasElement] = (0..<4).map { word in
        .stroke(Stroke(tool: .pen, color: .inkBlue, width: 2.5, points: (0..<24).map { i in
            StrokePoint(x: Float(330 + word * 58) + Float(i) * 1.75, y: 312 + sin(Float(i) * 0.8) * 10)
        }))
    }
    try doc.apply(.add(squiggles), to: page.id)
    _ = try doc.addPage()
    try doc.save()
    let indexer = SearchIndexer(index: try SearchIndex(rootURL: root))
    let seeded = (0..<4).map { IndexedWord(text: "word\($0)", rect: CGRect(x: 330 + $0 * 58, y: 300, width: 42, height: 24)) }
    let hash = try #require(SearchIndexer.hash(.handwriting, page: page, content: try doc.content(for: page.id)))
    try indexer.index.upsert(notebookID: doc.notebook.id, pageID: page.id, source: .handwriting, words: seeded, hash: hash)
    try await indexer.reindexAll(store) // the stored fingerprint matches: nothing is read again
    #expect(try indexer.index.words(notebookID: doc.notebook.id, pageID: page.id)[.handwriting] == seeded)
    return (store, doc, indexer, seeded)
}

/// Delete a page, let the index catch up (it drops the page's rows), then undo: the page's OCR words come back
/// without running Vision again. Before, they were read again from the ink, so the Batch5b reflow test lost its
/// stand-in words whenever indexing ran between its delete and its undo.
@MainActor
@Test func undoingAPageDeleteReusesItsOCRWords() async throws {
    let root = testTempURL("MarginSearchTests")
    let (store, doc, indexer, seeded) = try await squigglePage(root)
    let nb = doc.notebook.id, page = doc.notebook.pages[0].id

    try doc.removePage(page)
    try doc.save()
    try await indexer.reindexAll(store)
    #expect(try indexer.index.words(notebookID: nb, pageID: page).isEmpty)
    #expect(try indexer.index.search(query: "word2").isEmpty)

    try doc.undo()
    try doc.save()
    #expect(doc.notebook.pages.first?.id == page)
    try await indexer.reindexAll(store)
    #expect(try indexer.index.words(notebookID: nb, pageID: page)[.handwriting] == seeded)
    let hit = try #require(try indexer.index.search(query: "word2").first)
    #expect(hit.pageID == page && hit.source == .handwriting && hit.matchRects == [seeded[2].rect])
}

/// A duplicated page has the same ink, so it gets the original's OCR words without a second Vision run.
@MainActor
@Test func aDuplicatedPageReusesTheOriginalsOCRWords() async throws {
    let root = testTempURL("MarginSearchTests")
    let (store, doc, indexer, seeded) = try await squigglePage(root)
    let copy = try doc.duplicatePage(doc.notebook.pages[0].id)
    try doc.save()
    try await indexer.reindexAll(store)
    #expect(try indexer.index.words(notebookID: doc.notebook.id, pageID: copy.id)[.handwriting] == seeded)
    #expect(Set(try indexer.index.search(query: "word1").compactMap(\.pageID)) == [doc.notebook.pages[0].id, copy.id])
}

/// Removed OCR rows are kept in memory for reuse, the newest `recentOCRLimit` only. Typed text is never reused.
@Test func recentlyRemovedOCRWordsAreKeptForALimitedNumberOfRows() throws {
    let index = try tempIndex()
    let nb = UUID(), limit = SearchIndex.recentOCRLimit
    for i in 0...limit {
        let page = UUID()
        try index.upsert(notebookID: nb, pageID: page, source: .handwriting, words: words("ink\(i)"), hash: "h\(i)")
        try index.remove(pageID: page)
    }
    let back = UUID()
    #expect(try !index.reuseOCR(notebookID: nb, pageID: back, source: .handwriting, hash: "h0")) // the oldest dropped out
    #expect(try index.hash(notebookID: nb, pageID: back, source: .handwriting) == nil)
    #expect(try index.reuseOCR(notebookID: nb, pageID: back, source: .handwriting, hash: "h\(limit)"))
    #expect(try index.words(notebookID: nb, pageID: back)[.handwriting] == words("ink\(limit)"))
    #expect(try index.search(query: "ink\(limit)").first?.pageID == back)
    #expect(termsInFile(index).count == 1)

    // Replacing a row keeps the old words too: undoing an ink edit gets them back.
    try index.upsert(notebookID: nb, pageID: back, source: .handwriting, words: words("edited"), hash: "e")
    #expect(try index.reuseOCR(notebookID: nb, pageID: back, source: .handwriting, hash: "h\(limit)"))
    #expect(try index.words(notebookID: nb, pageID: back)[.handwriting] == words("ink\(limit)"))

    try index.upsert(notebookID: nb, pageID: back, source: .typed, words: words("typed"), hash: "t")
    try index.remove(pageID: back)
    #expect(try !index.reuseOCR(notebookID: nb, pageID: back, source: .typed, hash: "t"))
}

/// PDF text is reused across notebooks only for the same PDF page as OCR saw it: same asset, page index, size and turn
/// (the hash). Another page of the PDF, a turned page or another size is read again. With `pdfURL` nil the indexer can't
/// read a PDF at all, so a row appearing there can only be a reused one; no Vision run is involved.
@Test func pdfTextIsReusedAcrossNotebooksOnlyForTheSamePDFPage() async throws {
    let indexer = SearchIndexer(index: try tempIndex())
    let size = PageSize(width: 300, height: 200)
    let original = PageInfo(size: size, pdfBacking: PDFPageRef(assetID: "asset", pageIndex: 0))
    let read = words("invoice total")
    let hash = try #require(SearchIndexer.hash(.pdf, page: original, content: PageContent(pageID: original.id)))
    try indexer.index.upsert(notebookID: UUID(), pageID: original.id, source: .pdf, words: read, hash: hash)

    // The same PDF page imported into another notebook: its words, without reading the PDF.
    let other = UUID()
    let copy = PageInfo(size: size, pdfBacking: PDFPageRef(assetID: "asset", pageIndex: 0))
    #expect(try await indexer.indexPage(notebookID: other, page: copy, content: PageContent(pageID: copy.id), pdfURL: nil).changed)
    #expect(try indexer.index.words(notebookID: other, pageID: copy.id)[.pdf] == read)

    let differentPages = [
        PageInfo(size: size, pdfBacking: PDFPageRef(assetID: "asset", pageIndex: 1)),               // another page
        PageInfo(size: size, pdfBacking: PDFPageRef(assetID: "asset", pageIndex: 0, rotation: 2)),   // turned (a half turn)
        PageInfo(size: PageSize(width: 600, height: 400), pdfBacking: PDFPageRef(assetID: "asset", pageIndex: 0)), // resized
        PageInfo(size: size, pdfBacking: PDFPageRef(assetID: "other", pageIndex: 0)),               // another PDF
    ]
    for page in differentPages {
        #expect(SearchIndexer.hash(.pdf, page: page, content: PageContent(pageID: page.id)) != hash)
        _ = try await indexer.indexPage(notebookID: other, page: page, content: PageContent(pageID: page.id), pdfURL: nil)
        #expect(try indexer.index.hash(notebookID: other, pageID: page.id, source: .pdf) == nil, "not reused")
    }
    // A handwriting row never answers for PDF text, even under the same hash string.
    #expect(try !indexer.index.reuseOCR(notebookID: other, pageID: UUID(), source: .handwriting, hash: hash))
}

// MARK: Benchmarks

/// 5,000 made-up words.
private func benchVocabulary(_ rng: inout SplitMix64) -> [String] {
    let syllables = ["ka", "lo", "mi", "ne", "ru", "ta", "vo", "shi", "pre", "con", "tion", "al", "er", "is", "ment", "ber", "dor", "fen", "gra", "hul"]
    return (0..<5000).map { _ in (0..<Int.random(in: 2...4, using: &rng)).map { _ in syllables.randomElement(using: &rng)! }.joined() }
}

private func percentile(_ times: [Double], _ q: Double) -> Double {
    times.sorted()[min(times.count - 1, Int(Double(times.count) * q))]
}

/// Bytes on disk, the write-ahead log included.
private func fileSize(_ index: SearchIndex) -> Int {
    ["", "-wal"].compactMap { try? FileManager.default.attributesOfItem(atPath: index.url.path + $0)[.size] as? Int }.reduce(0, +)
}

// Search query p95 for the milestone M1/M3 benchmark table. Only with MARGIN_BENCH=1 (6-23 s).
@Test(.enabled(if: benchEnabled, "set MARGIN_BENCH=1 to run benchmarks"))
func benchmarkTenThousandTypedPages() async throws {
    var rng = SplitMix64(seed: 42)
    let vocabulary = benchVocabulary(&rng)

    let index = try tempIndex()
    defer { try? FileManager.default.removeItem(at: index.url.deletingLastPathComponent()) } // ~40 MB
    let indexer = SearchIndexer(index: index)
    let nb = UUID()
    let clock = ContinuousClock()
    let pages = 10_000
    let indexTime = try await clock.measure {
        for _ in 0..<pages {
            let text = (0..<150).map { _ in vocabulary.randomElement(using: &rng)! }.joined(separator: " ")
            let page = PageInfo()
            let content = PageContent(pageID: page.id, elements: [.text(TextElement(frame: CGRect(x: 40, y: 40, width: 500, height: 760), text: text, fontSize: 12))])
            try await indexer.indexPage(notebookID: nb, page: page, content: content, pdfURL: nil)
        }
    }
    let bytes = fileSize(index)

    var full: [Double] = [], short: [Double] = []
    for i in 0..<50 {
        let word = vocabulary.randomElement(using: &rng)!
        let q = i % 5 == 4 ? String(word.prefix(2)) : i % 5 == 3 ? "\(word) \(vocabulary.randomElement(using: &rng)!)" : word
        let d = try clock.measure { _ = try index.search(query: q, limit: 20) }
        if i % 5 == 4 { short.append(ms(d)) } else { full.append(ms(d)) }
    }
    print(String(format: "[bench] index %d typed pages x 150 words: %.0f ms (%.2f ms/page), db %.1f MB (%.0f bytes/page)",
                 pages, ms(indexTime), ms(indexTime) / Double(pages), Double(bytes) / 1e6, Double(bytes) / Double(pages)))
    print(String(format: "[bench] query @10k pages, limit 20: words p50 %.2f ms p95 %.2f ms; 2-letter prefixes p50 %.2f ms p95 %.2f ms",
                 percentile(full, 0.5), percentile(full, 0.95), percentile(short, 0.5), percentile(short, 0.95)))
    #expect(ms(indexTime) < 300_000)
    // Target is 100 ms p95 (printed above). The hard limit is loose so a loaded machine does not fail the run.
    #expect(percentile(full, 0.95) < 1000)
}

/// `word` with one letter replaced by a random one, like an OCR slip.
private func slipped(_ word: String, _ rng: inout SplitMix64) -> String {
    var chars = Array(word)
    let letters = Array("abcdefghijklmnopqrstuvwxyz")
    chars[Int.random(in: 0..<chars.count, using: &rng)] = letters[Int.random(in: 0..<letters.count, using: &rng)]
    return String(chars)
}

// Similar-word search at 10,000 handwritten pages (ADR-026). Only with MARGIN_BENCH=1; CI runs it in its own step.
// 6% of written words are OCR slips and 3% carry an alternate, so the index holds many more distinct OCR terms than
// a clean vocabulary would.
@Test(.enabled(if: benchEnabled, "set MARGIN_BENCH=1 to run benchmarks"))
func benchmarkTenThousandHandwritingPages() throws {
    var rng = SplitMix64(seed: 7)
    let vocabulary = benchVocabulary(&rng)
    let known = Set(vocabulary)

    let index = try tempIndex()
    let nb = UUID()
    let clock = ContinuousClock()
    let pages = 10_000
    let indexTime = try clock.measure {
        for _ in 0..<pages {
            var written: [IndexedWord] = []
            for i in 0..<150 {
                let word = vocabulary.randomElement(using: &rng)!
                let roll = Int.random(in: 0..<100, using: &rng)
                let text = roll < 6 ? slipped(word, &rng) : word
                var alternates: [String] = []
                if roll < 3 { alternates = [word] } else if roll >= 6 && roll < 9 { alternates = [slipped(word, &rng)] }
                let rect = CGRect(x: CGFloat(i % 10) * 50, y: CGFloat(i / 10) * 30, width: 45, height: 20)
                written.append(IndexedWord(text: text, rect: rect, alternates: alternates))
            }
            try index.upsert(notebookID: nb, pageID: UUID(), source: .handwriting, words: written, hash: "h")
        }
    }
    let bytes = fileSize(index)

    // The first similar query starts loading the terms in the background, once per process, and doesn't wait.
    let first = try clock.measure { _ = try index.search(query: "zzzzqqqq", limit: 20) }
    let load = clock.measure { index.waitForSimilarTerms() }
    var exact: [Double] = [], slips: [Double] = [], pairs: [Double] = []
    var found = 0
    for i in 0..<90 {
        let word = vocabulary.randomElement(using: &rng)!
        var slip = slipped(word, &rng)
        while known.contains(slip) { slip = slipped(word, &rng) }
        if i < 40 {
            let d = try clock.measure { _ = try index.search(query: word, limit: 20) }
            exact.append(ms(d))
        } else if i < 80 {
            var hits: [SearchHit] = []
            let d = try clock.measure { hits = try index.search(query: slip, limit: 20) }
            slips.append(ms(d))
            if hits.contains(where: { $0.isSimilar }) { found += 1 }
        } else {
            let other = slipped(vocabulary.randomElement(using: &rng)!, &rng)
            let query = "\(slip) \(other)"
            let d = try clock.measure { _ = try index.search(query: query, limit: 20) }
            pairs.append(ms(d))
        }
    }
    print(String(format: "[bench] index %d handwritten pages x 150 words (6%% slips, 3%% alternates): %.0f ms (%.2f ms/page), db %.1f MB, %d OCR terms",
                 pages, ms(indexTime), ms(indexTime) / Double(pages), Double(bytes) / 1e6, termsInFile(index).count))
    print(String(format: "[bench] similar search @10k handwritten pages, limit 20: first search %.2f ms, terms in memory %.0f ms later (background, once); whole words p50 %.2f p95 %.2f ms; one slip p50 %.2f p95 %.2f ms (similar hit for %d/40); two slips p50 %.2f p95 %.2f ms",
                 ms(first), ms(load), percentile(exact, 0.5), percentile(exact, 0.95), percentile(slips, 0.5), percentile(slips, 0.95), found, percentile(pairs, 0.5), percentile(pairs, 0.95)))
    #expect(ms(first) < 1000, "the first search must not wait for the terms to load")
    #expect(found >= 30, "a one-letter slip of a 4+ letter word should usually find the word")
    // Target is 100 ms p95 (printed above). The hard limit is loose so a loaded machine does not fail the run.
    #expect(percentile(slips, 0.95) < 1000 && percentile(pairs, 0.95) < 1000)
}

@Test(.enabled(if: benchEnabled, "set MARGIN_BENCH=1 to run benchmarks"),
      .enabled(if: visionAvailable, "Vision text recognition is unavailable here"))
func benchmarkHandwritingOCR() async throws {
    let page = PageInfo(size: .a4)
    var elements: [CanvasElement] = []
    for (i, line) in ["Meeting notes for the", "quarterly planning review", "budget travel hiring", "next steps and owners"].enumerated() {
        elements += tracedStrokes(line, size: 36, baseline: CGPoint(x: 50, y: 120 + CGFloat(i) * 70))
    }
    let content = PageContent(pageID: page.id, elements: elements)
    let clock = ContinuousClock()
    var words: [IndexedWord] = []
    // The first call in a process may include loading Vision's models; the second is the steady state.
    let first = try await clock.measure { words = try await HandwritingRecognizer.recognize(page: page, content: content) }
    let second = try await clock.measure { words = try await HandwritingRecognizer.recognize(page: page, content: content) }
    print(String(format: "[bench] OCR one handwritten A4 page (%d strokes, render + Vision .accurate): first %.0f ms, then %.0f ms, %d words",
                 elements.count, ms(first), ms(second), words.count))
    #expect(words.count >= 8)
    #expect(ms(second) < 20_000)
}

// MARK: In-document find (complete, per source)

/// The find bar asks for every row of one notebook, per source, so a common word in a long PDF neither loses
/// matches to the old 100-row cap nor leaves a scope chip empty because other sources filled the cap.
@Test func notebookFindReturnsEveryRowAndScopesFilterCorrectly() throws {
    let index = try tempIndex()
    let notebook = UUID(), other = UUID()
    var pages: [UUID] = []
    func add(_ source: SearchSource, _ count: Int) throws {
        for i in 0..<count {
            let page = UUID()
            pages.append(page)
            try index.upsert(notebookID: notebook, pageID: page, source: source, words: words("the common word \(i)"), hash: "\(source)\(i)")
        }
    }
    try add(.pdf, 180)
    try add(.typed, 70)
    try add(.handwriting, 40)
    try index.upsert(notebookID: other, pageID: UUID(), source: .typed, words: words("common elsewhere"), hash: "o")

    // The library search still stops at its limit; the find does not.
    #expect(try index.search(query: "common", notebookID: notebook, limit: 100, matching: .exact).count == 100)
    let result = try index.find(query: "common", notebookID: notebook, matching: .exact)
    #expect(result.hits.count == 290)
    #expect(result.truncated.isEmpty)
    #expect(Set(result.hits.map(\.notebookID)) == [notebook])

    var find = DocumentFind(query: "common")
    find.update(result, pageOrder: pages)
    #expect(find.matches.count == 290)
    #expect(find.countText == "1 of 290")
    find.setScope(.handwriting)
    #expect(find.matches.count == 40)
    #expect(find.matches.allSatisfy { $0.source == .handwriting })
    find.setScope(.typed)
    #expect(find.matches.count == 70)
    find.setScope(.pdf)
    #expect(find.matches.count == 180)
    #expect(find.matchesByPage.count == 180)
    #expect(find.matchesByPage.values.allSatisfy { $0.count == 1 })
}

@Test func notebookFindCapsEachSourceAndSaysSo() throws {
    let index = try tempIndex()
    let notebook = UUID()
    var pages: [UUID] = []
    for i in 0..<12 {
        let page = UUID()
        pages.append(page)
        try index.upsert(notebookID: notebook, pageID: page, source: i < 9 ? .pdf : .handwriting,
                         words: words("common \(i)"), hash: "\(i)")
    }
    let result = try index.find(query: "common", notebookID: notebook, limitPerSource: 5, matching: .exact)
    #expect(result.truncated == [.pdf])
    // The handwriting rows are all there, though the PDF alone would have filled a shared cap.
    #expect(result.hits.filter { $0.source == .handwriting }.count == 3)
    #expect(result.hits.filter { $0.source == .pdf }.count == 5)

    var find = DocumentFind()
    find.update(result, pageOrder: pages)
    #expect(find.countText == "1 of 8+")
    find.setScope(.handwriting)
    #expect(find.countText == "1 of 3") // complete: only PDF was cut
}
