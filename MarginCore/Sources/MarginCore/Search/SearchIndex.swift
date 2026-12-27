import CoreGraphics
import Foundation
import SQLite3
import Synchronization

/// Where a piece of indexed text came from.
public enum SearchSource: String, Sendable, CaseIterable {
    case title, typed, handwriting, pdf
    /// A page's bookmark title (`PageInfo.bookmark`). Like a notebook title, its words have no place on the page.
    case bookmark

    /// Whether this source's words have boxes on the page. Title and bookmark words are stored as `.zero`, and
    /// their hits have no `matchRects`.
    var hasWordBoxes: Bool { self != .title && self != .bookmark }

    /// Text read by OCR (handwriting and PDF pages). Only these get hidden alternates and similar-word matches.
    var isOCR: Bool { self == .handwriting || self == .pdf }
}

/// What `SearchIndex.find` returns: every matching row of one notebook, and the sources cut at the cap.
public struct NotebookFindResult: Equatable, Sendable {
    /// Rows per source before the find stops and says "5000+". High enough that a 500-page PDF's common words fit.
    static let defaultLimit = 5000
    /// The sources with places on the page, in the order they are searched.
    public static let sources: [SearchSource] = [.typed, .handwriting, .pdf]
    public var hits: [SearchHit] = []
    public var truncated: Set<SearchSource> = []
    public init(hits: [SearchHit] = [], truncated: Set<SearchSource> = []) {
        self.hits = hits
        self.truncated = truncated
    }
}

/// One word and where it sits on its page (points, origin top-left). Title and bookmark words use `.zero`.
public struct IndexedWord: Hashable, Sendable {
    public var text: String
    public var rect: CGRect
    /// Other readings OCR gave for this word (Vision's 2nd and 3rd candidates). Searchable, never shown:
    /// `SearchIndex.words` returns them empty.
    var alternates: [String]

    public init(text: String, rect: CGRect, alternates: [String] = []) {
        self.text = text
        self.rect = rect
        self.alternates = alternates
    }
}

public struct SearchHit: Hashable, Sendable {
    public var notebookID: UUID
    /// nil for a notebook-title hit.
    public var pageID: UUID?
    public var source: SearchSource
    /// A short excerpt around the match. Matched words carry `inlinePresentationIntent = .stronglyEmphasized`.
    public var snippet: AttributedString
    /// Every matched word on this page for this source, in page points. Empty for title and bookmark hits.
    public var matchRects: [CGRect]
    /// A similar match: the page's OCR text has a word close to the query ("meating" for "meeting"), or another
    /// reading of a word matches, but not the query as typed. Listed after every exact hit; show it as
    /// "Similar match". `matchRects` point at the similar words.
    public var isSimilar: Bool

    public init(notebookID: UUID, pageID: UUID?, source: SearchSource, snippet: AttributedString = "", matchRects: [CGRect] = [],
                isSimilar: Bool = false) {
        self.notebookID = notebookID
        self.pageID = pageID
        self.source = source
        self.snippet = snippet
        self.matchRects = matchRects
        self.isSimilar = isSimilar
    }
}

struct SearchIndexError: Error, CustomStringConvertible {
    var code: Int32
    var description: String

    /// The file itself is damaged or not ours, so only a new one helps. Every other code (busy, disk full, I/O, no
    /// permission, out of memory) says nothing about the file's content. The low byte is the primary result code.
    var meansUnusableFile: Bool {
        let primary = code & 0xFF
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
    }
}

/// Full-text index over every notebook: an FTS5 table plus one `docs` row per (notebook, page, source)
/// holding the word boxes and the hash of the content that produced them.
///
/// FTS columns: `text` is the words as read, joined by single spaces; `alt` (OCR rows only, else NULL) holds
/// each word's hidden alternates in the same slots (slot i follows the i-th space, alternates joined by "/"),
/// so an alternate's match maps to word i's box. Table `terms` counts the OCR rows each OCR token is in, for
/// similar-word matching (ADR-026).
///
/// A rebuildable cache, like `index.bin` (ADR-007): a damaged file or another schema version is deleted and
/// recreated empty, and the indexer fills it again. Any other error while opening throws and leaves the file alone,
/// since rebuilding means reading all handwriting again. Thread-safe; calls are serialised by a lock.
public final class SearchIndex: @unchecked Sendable {
    /// Any other version is dropped and rebuilt.
    static let schemaVersion = 3

    /// How loosely `search` and `find` match. `exact`: the shown text only, as typed (prefix per word, exact phrases);
    /// for Ask AI. `alternates`: then OCR rows whose hidden alternates match (for measurements). `similar`: then also OCR
    /// words a few OCR slips away from a query word of 4+ letters (ADR-026).
    enum Matching: Sendable { case exact, alternates, similar }

    public let url: URL
    let lock = NSLock()
    /// Goes up when a search may find something else: words stored or dropped, or all similar terms in memory. Not
    /// behind `lock`, which a long search holds.
    private let changeCount = Mutex(1)
    var changes: Int { changeCount.withLock { $0 } }
    private func noteChange() { changeCount.withLock { $0 += 1 } }
    private var db: OpaquePointer?
    /// Prepared statements by SQL text, a fixed set of about 25. Guarded by `lock` and finalized in `close()`.
    private var stmtCache: [String: OpaquePointer] = [:]
    /// The `terms` table in memory, complete once `termsLoad` says so (see `similarTerms`). Every committed change goes
    /// in at once, also during the load: a batch read later has it too, and putting a term in or taking it out twice
    /// does nothing. Guarded by `lock`, like everything below.
    private(set) var terms = SimilarTerms()
    enum TermsLoad { case notStarted, running, done }
    private(set) var termsLoad = TermsLoad.notStarted
    /// Term changes made by the open transaction: now in the `terms` table, or no longer. They go into `terms` on commit.
    private var uncommittedTerms: [(term: String, present: Bool)] = []
    /// A `terms` table up to this size is read on the query path; a bigger one loads in the background.
    var inlineTermLimit = 2000
    /// OCR rows removed or replaced lately, by `recentKey(source, hash)`, and their order (oldest first). `reuseOCR`
    /// gives their words back when the same content returns (undo of a page delete or of an ink edit), so Vision isn't
    /// run again. Memory only and bounded: a cache of a cache, never the only copy of anything.
    private var recentOCR: [String: Row] = [:]
    private var recentOCROrder: [String] = []
    static let recentOCRLimit = 64

    /// One row as stored: words joined by single spaces, their alternates in the same slots (nil when none), and
    /// their boxes (see `upsert`).
    private struct Row {
        var text: String
        var alt: String?
        var rects: Data
    }

    /// The most similar hits one search returns. Fewer when the query also has exact hits: the word is then read
    /// fine elsewhere, so loose matches are mostly other words that look alike. Similar hits are a fallback, and a
    /// long list of them is mostly noise (ADR-026).
    static let similarHitsAfterExact = 5
    static let similarHitsAlone = 20

    private static let entriesSchema = "fts5(text, alt, tokenize='unicode61 remove_diacritics 2', prefix='2 3')"

    public convenience init(rootURL: URL) throws {
        try self.init(url: rootURL.appending(path: "search.sqlite"))
    }

    /// Throws `SearchIndexError` when the file can't be opened right now (busy, disk full, no permission): try again
    /// later, the file is untouched.
    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try open() } catch {
            close()
            guard (error as? SearchIndexError)?.meansUnusableFile == true else { throw error }
            try startEmptyFile()
        }
    }

    /// Replaces the file with an empty one, for damage found after opening. This object goes on working, so searches
    /// and Ask AI that hold it need no new one. The connection is closed before its file is deleted (deleting a
    /// database that is in use can damage the new one). When it throws, every later call throws too: drop the object.
    func rebuild() throws {
        try lock.withLock {
            close()
            terms = SimilarTerms()
            termsLoad = .done // the new file has none; a background load still running finds only what is written from now on
            recentOCR = [:]
            recentOCROrder = []
            do { try startEmptyFile() } catch {
                close()
                throw error
            }
            noteChange()
        }
    }

    /// Call with no connection open.
    private func startEmptyFile() throws {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        try open()
    }

    deinit { close() }

    private func close() {
        for stmt in stmtCache.values { sqlite3_finalize(stmt) }
        stmtCache.removeAll()
        sqlite3_close_v2(db)
        db = nil
    }

    private func open() throws {
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK
        else { throw error() }
        sqlite3_busy_timeout(db, 2000)
        // A file that isn't a database opens fine and fails here, on the first read.
        do { try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL") } catch let error as SearchIndexError {
            // Nothing is wrong with this SQL, so a plain SQLITE_ERROR is about the file: a header asking for a format
            // SQLite doesn't know ("unsupported file format"). Only here; later it is an ordinary SQL error.
            guard error.code & 0xFF == SQLITE_ERROR else { throw error }
            throw SearchIndexError(code: SQLITE_NOTADB, description: error.description)
        }
        if try pragmaUserVersion() == Self.schemaVersion { return }
        // page is '' for title rows, so the unique key works without NULLs.
        // checkpoints: per page, the file stamp `SearchIndexer.reindexAll` last read in full (see `SearchIndexer.stamp`).
        // terms: OCR token -> number of OCR rows holding it (see `adjustTerms`).
        // docs_hash: for `reuseOCR`'s lookup by content hash.
        try transaction {
            // Asked again under the write lock: another connection may just have created the tables.
            let version = try pragmaUserVersion()
            if version == Self.schemaVersion { return }
            let tables = try integer("SELECT count(*) FROM sqlite_master")
            // Another version, or tables without one: this build can't use the file. `init` deletes it and starts empty.
            guard version == 0, tables == 0 else {
                throw SearchIndexError(code: SQLITE_NOTADB, description: "schema version \(version), \(tables) tables")
            }
            try exec("""
                CREATE TABLE docs(id INTEGER PRIMARY KEY, notebook TEXT NOT NULL, page TEXT NOT NULL,
                                  source TEXT NOT NULL, hash TEXT NOT NULL, rects BLOB);
                CREATE UNIQUE INDEX docs_key ON docs(notebook, page, source);
                CREATE INDEX docs_page ON docs(page);
                CREATE INDEX docs_hash ON docs(hash);
                CREATE VIRTUAL TABLE entries USING \(Self.entriesSchema);
                CREATE TABLE checkpoints(notebook TEXT NOT NULL, page TEXT NOT NULL, stamp TEXT NOT NULL,
                                         PRIMARY KEY(notebook, page));
                CREATE TABLE terms(term TEXT PRIMARY KEY, refs INTEGER NOT NULL) WITHOUT ROWID;
                PRAGMA user_version=\(Self.schemaVersion);
                """)
        }
    }

    private func pragmaUserVersion() throws -> Int { try integer("PRAGMA user_version") }

    private func integer(_ sql: String) throws -> Int {
        var value = 0
        try run(sql) { value = Int(sqlite3_column_int64($0, 0)) }
        return value
    }

    // MARK: Writing

    /// The one row of `docs` for `key(_:_:_:)`.
    private static let rowKey = "notebook = ?1 AND page = ?2 AND source = ?3"

    private static func key(_ notebookID: UUID, _ pageID: UUID?, _ source: SearchSource) -> [Any?] {
        [notebookID.uuidString, pageID?.uuidString ?? "", source.rawValue]
    }

    /// Replaces this page's words for `source`. `hash` identifies the content they came from (see `hash`).
    func upsert(notebookID: UUID, pageID: UUID?, source: SearchSource, words: [IndexedWord], hash: String) throws {
        // Words are joined by single spaces, so word i is the text after the i-th space (see `search`).
        let words = words.compactMap { w -> IndexedWord? in
            let clean = Self.clean(w.text)
            guard !clean.isEmpty else { return nil }
            let alternates = source.isOCR ? w.alternates.map(Self.clean).filter { !$0.isEmpty && $0 != clean } : []
            return IndexedWord(text: clean, rect: w.rect, alternates: alternates)
        }
        let text = words.map(\.text).joined(separator: " ")
        // Same slots as `text`; "/" separates tokens for FTS but is not a space, so slot numbers stay word numbers.
        let hasAlternates = words.contains { !$0.alternates.isEmpty }
        let alt = hasAlternates ? words.map { $0.alternates.joined(separator: "/") }.joined(separator: " ") : nil
        // 4 little-endian Int16 per word, in half points: 8 bytes a word, so a page's boxes stay inline in its row.
        // ponytail: clamps at ±16383 pt; widen to Int32 when infinite canvases grow past that.
        let rects = words.flatMap { w in
            [w.rect.minX, w.rect.minY, w.rect.width, w.rect.height].map { Int16(clamping: Int(($0 * 2).rounded())) }
        }
        let row = Row(text: text, alt: alt, rects: rects.withUnsafeBytes { Data($0) })
        try lock.withLock { try write(notebookID: notebookID, pageID: pageID, source: source, hash: hash, row: row) }
    }

    /// Gives this page the words OCR already read from the same content (`hash`, see `SearchIndexer.hash`), so Vision
    /// isn't run again: from another page that holds that content now (a duplicated page, a copy in another notebook),
    /// or from a row removed or replaced lately (a page deleted and brought back by undo, an ink edit undone).
    /// Handwriting and PDF only. False when no such words are known; nothing is written then.
    func reuseOCR(notebookID: UUID, pageID: UUID?, source: SearchSource, hash: String) throws -> Bool {
        guard source.isOCR else { return false }
        return try lock.withLock {
            var found: Row?
            try run("""
                SELECT e.text, e.alt, d.rects FROM docs d JOIN entries e ON e.rowid = d.id
                WHERE d.hash = ?1 AND d.source = ?2 LIMIT 1
                """, [hash, source.rawValue]) { s in
                found = Row(text: Self.text(s, 0) ?? "", alt: Self.text(s, 1), rects: Self.blob(s, 2))
            }
            guard let row = found ?? recentOCR[Self.recentKey(source.rawValue, hash)] else { return false }
            try write(notebookID: notebookID, pageID: pageID, source: source, hash: hash, row: row)
            return true
        }
    }

    /// Replaces this page's row for `source` with `row`. Call with `lock` held.
    private func write(notebookID: UUID, pageID: UUID?, source: SearchSource, hash: String, row: Row) throws {
        let key = Self.key(notebookID, pageID, source)
        try transaction {
            // One net change per term, so re-indexing an unchanged page leaves `terms` alone.
            var delta = try removingOCRRows(Self.rowKey, key)
            if source.isOCR {
                for term in SimilarWords.terms([row.text, row.alt]) { delta[term, default: 0] += 1 }
            }
            try adjustTerms(delta)
            try deleteRows(Self.rowKey, key)
            try run("DELETE FROM checkpoints WHERE notebook = ?1 AND page = ?2", Array(key.prefix(2)))
            try run("INSERT INTO docs(notebook, page, source, hash, rects) VALUES (?1, ?2, ?3, ?4, ?5)", key + [hash, row.rects])
            try run("INSERT INTO entries(rowid, text, alt) VALUES (?1, ?2, ?3)", [Int(sqlite3_last_insert_rowid(db)), row.text, row.alt])
        }
        noteChange()
    }

    public func remove(notebookID: UUID) throws { try removeAll("notebook = ?1", notebookID) }

    public func remove(pageID: UUID) throws { try removeAll("page = ?1", pageID) }

    private func removeAll(_ condition: String, _ id: UUID) throws {
        try lock.withLock {
            try transaction {
                try delete(condition, [id.uuidString])
                try run("DELETE FROM checkpoints WHERE \(condition)", [id.uuidString])
            }
            noteChange()
        }
    }

    func remove(notebookID: UUID, pageID: UUID?, source: SearchSource) throws {
        let key = Self.key(notebookID, pageID, source)
        try lock.withLock {
            try transaction {
                try delete(Self.rowKey, key)
                try run("DELETE FROM checkpoints WHERE notebook = ?1 AND page = ?2", Array(key.prefix(2)))
            }
            noteChange()
        }
    }

    // MARK: Checkpoints

    /// Page → stamp of the file content its rows were last built from, for one notebook.
    func checkpoints(notebookID: UUID) throws -> [UUID: String] {
        var out: [UUID: String] = [:]
        try lock.withLock {
            try run("SELECT page, stamp FROM checkpoints WHERE notebook = ?1", [notebookID.uuidString]) {
                if let id = Self.uuid($0, 0), let stamp = Self.text($0, 1) { out[id] = stamp }
            }
        }
        return out
    }

    /// Records stamps for pages just indexed from their saved files, in one transaction.
    func setCheckpoints(notebookID: UUID, _ stamps: [UUID: String]) throws {
        guard !stamps.isEmpty else { return }
        try lock.withLock {
            try transaction {
                for (page, stamp) in stamps {
                    try run("INSERT OR REPLACE INTO checkpoints(page, notebook, stamp) VALUES (?1, ?2, ?3)",
                            [page.uuidString, notebookID.uuidString, stamp])
                }
            }
        }
    }

    private func delete(_ condition: String, _ args: [Any?]) throws {
        try adjustTerms(try removingOCRRows(condition, args))
        try deleteRows(condition, args)
    }

    private func deleteRows(_ condition: String, _ args: [Any?]) throws {
        try run("DELETE FROM entries WHERE rowid IN (SELECT id FROM docs WHERE \(condition))", args)
        try run("DELETE FROM docs WHERE \(condition)", args)
    }

    /// -1 for every term of each OCR row matching `condition`, which is about to be deleted. Each row is also kept in
    /// `recentOCR`, so `reuseOCR` can give its words back.
    private func removingOCRRows(_ condition: String, _ args: [Any?]) throws -> [String: Int] {
        var delta: [String: Int] = [:]
        try run("""
            SELECT e.text, e.alt, d.source, d.hash, d.rects FROM entries e JOIN docs d ON d.id = e.rowid WHERE e.rowid IN
                (SELECT id FROM docs WHERE source IN ('handwriting', 'pdf') AND (\(condition)))
            """, args) { s in
            let text = Self.text(s, 0), alt = Self.text(s, 1)
            for term in SimilarWords.terms([text, alt]) { delta[term, default: 0] -= 1 }
            if let source = Self.text(s, 2), let hash = Self.text(s, 3) {
                remember(Self.recentKey(source, hash), Row(text: text ?? "", alt: alt, rects: Self.blob(s, 4)))
            }
        }
        return delta
    }

    /// Adds a removed OCR row to `recentOCR`, dropping the oldest beyond `recentOCRLimit`. Call with `lock` held.
    /// A content hash always stands for the same words, so a row kept from a transaction that rolls back is still right.
    private func remember(_ key: String, _ row: Row) {
        if recentOCR.updateValue(row, forKey: key) != nil { recentOCROrder.removeAll { $0 == key } }
        recentOCROrder.append(key)
        while recentOCROrder.count > Self.recentOCRLimit { recentOCR[recentOCROrder.removeFirst()] = nil }
    }

    private static func recentKey(_ source: String, _ hash: String) -> String { source + " " + hash }

    /// Adds `delta` to each term's row count in `terms`, drops terms no row holds any more, and queues the change for
    /// the in-memory copy (applied when the transaction commits). Call inside a transaction.
    private func adjustTerms(_ delta: [String: Int]) throws {
        for (term, by) in delta where by != 0 {
            try run("INSERT INTO terms(term, refs) VALUES (?1, ?2) ON CONFLICT(term) DO UPDATE SET refs = refs + excluded.refs", [term, by])
            if by < 0 { try run("DELETE FROM terms WHERE term = ?1 AND refs <= 0", [term]) }
            if by > 0 || sqlite3_changes(db) > 0 { uncommittedTerms.append((term, by > 0)) }
        }
    }

    /// The OCR terms in memory, or nil while they load. Call with `lock` held.
    ///
    /// A small table (up to `inlineTermLimit` terms) is read here and now. The rest of a bigger one loads in the
    /// background: at 10,000 handwritten pages reading it takes a second or more in a debug build, and the first search
    /// must not wait for it. Until it's in, searches match hidden alternates but not similar words.
    private func similarTerms() throws -> SimilarTerms? {
        if termsLoad == .notStarted {
            var last = ""
            if try readTerms(after: &last, count: inlineTermLimit + 1) { termsLoad = .done } else { startLoadingTerms(after: last) }
        }
        return termsLoad == .done ? terms : nil
    }

    /// Starts loading the OCR terms for similar matches in the background, so the first searches find similar words
    /// too. Optional: the first search that needs them starts the load itself.
    func prepareSimilarTerms() {
        lock.withLock { if termsLoad == .notStarted { startLoadingTerms(after: "") } }
    }

    /// Call with `lock` held. The load holds it for one batch at a time, so searches and writes go on in between.
    private func startLoadingTerms(after first: String) {
        termsLoad = .running
        DispatchQueue.global(qos: .utility).async { [self] in
            var last = first, more = true
            while more {
                more = lock.withLock {
                    do {
                        if try readTerms(after: &last, count: 1000) { termsLoad = .done; noteChange() }
                    } catch { termsLoad = .notStarted } // the next search that needs the terms tries again
                    return termsLoad == .running
                }
                Thread.sleep(forTimeInterval: 0.0005) // `lock` isn't fair: without a gap a search waits for the whole load
            }
        }
    }

    /// Puts the next `count` terms of the table into `terms`. True when there are no more.
    private func readTerms(after last: inout String, count: Int) throws -> Bool {
        var read = 0
        try run("SELECT term FROM terms WHERE term > ?1 ORDER BY term LIMIT ?2", [last, count]) { s in
            guard let term = Self.text(s, 0) else { return }
            terms.insert(term)
            last = term
            read += 1
        }
        return read < count
    }

    // MARK: Reading

    /// The hash stored with this page's words for `source`, or nil if it isn't indexed.
    func hash(notebookID: UUID, pageID: UUID?, source: SearchSource) throws -> String? {
        var hash: String?
        try lock.withLock {
            try run("SELECT hash FROM docs WHERE \(Self.rowKey)",
                    Self.key(notebookID, pageID, source)) { hash = Self.text($0, 0) }
        }
        return hash
    }

    func indexedNotebookIDs() throws -> Set<UUID> {
        try ids("SELECT notebook FROM docs UNION SELECT notebook FROM checkpoints")
    }

    func indexedPageIDs(notebookID: UUID) throws -> Set<UUID> {
        // Checkpoints too: an empty page has no docs rows but does have a checkpoint.
        try ids("SELECT page FROM docs WHERE notebook = ?1 UNION SELECT page FROM checkpoints WHERE notebook = ?1", [notebookID.uuidString])
    }

    private func ids(_ sql: String, _ args: [Any?] = []) throws -> Set<UUID> {
        var ids: Set<UUID> = []
        try lock.withLock {
            try run(sql, args) { if let id = Self.uuid($0, 0) { ids.insert(id) } }
        }
        return ids
    }

    /// Best matches first: every exact hit (bm25), then similar hits (`SearchHit.isSimilar`). `query` is what the
    /// user typed; see `ftsQuery` for the syntax.
    /// `anyTerm`: a page matches when it has any of the terms, not all (AI retrieval over a question).
    func search(query: String, notebookID: UUID? = nil, limit: Int = 50, anyTerm: Bool = false,
                matching: Matching = .similar) throws -> [SearchHit] {
        let parts = Self.queryParts(query)
        guard limit > 0, let exact = Self.ftsQuery(parts, anyTerm: anyTerm) else { return [] }
        return try lock.withLock {
            var seen: Set<Int64> = []
            let hits = try hitRows(match: "{text} : (\(exact))", notebookID: notebookID, limit: limit, similar: false, seen: &seen)
            return try hits + similarHits(parts, anyTerm: anyTerm, notebookID: notebookID, exactHits: hits.count,
                                          room: limit - hits.count, matching: matching, seen: &seen)
        }
    }

    /// Every row of one notebook that matches `query`, for the in-document find bar. Unlike `search`, which keeps the
    /// best `limit` rows of the whole result, this asks for each placed source (typed, handwriting, PDF) separately,
    /// so a scope chip never loses its matches to another source's rows. Each source stops at `limitPerSource` rows
    /// (memory bound for huge PDFs) and is then listed in `truncated`. Similar OCR hits follow, as in `search`.
    func find(query: String, notebookID: UUID, limitPerSource: Int = NotebookFindResult.defaultLimit,
              matching: Matching = .similar) throws -> NotebookFindResult {
        let parts = Self.queryParts(query)
        guard limitPerSource > 0, let exact = Self.ftsQuery(parts, anyTerm: false) else { return NotebookFindResult() }
        var result = NotebookFindResult()
        try lock.withLock {
            var seen: Set<Int64> = []
            for source in NotebookFindResult.sources {
                // One row past the cap tells a full source from a cut one.
                var rows = try hitRows(match: "{text} : (\(exact))", notebookID: notebookID, limit: limitPerSource + 1,
                                       similar: false, source: source, seen: &seen)
                if rows.count > limitPerSource {
                    rows.removeLast()
                    result.truncated.insert(source)
                }
                result.hits += rows
            }
            result.hits += try similarHits(parts, anyTerm: false, notebookID: notebookID, exactHits: result.hits.count,
                                           room: .max, matching: matching, seen: &seen)
        }
        return result
    }

    /// The hits after the exact ones: OCR rows only, only while there is `room`, and at most a few
    /// (`similarHitsAfterExact`). Call with `lock` held.
    private func similarHits(_ parts: [QueryPart], anyTerm: Bool, notebookID: UUID?, exactHits: Int, room: Int, matching: Matching,
                             seen: inout Set<Int64>) throws -> [SearchHit] {
        guard matching != .exact, room > 0, parts.contains(where: \.isWord) else { return [] }
        // nil while the terms load in the background: alternates only, for now.
        let terms = matching == .similar ? try similarTerms() : nil
        if let terms, terms.count == 0 { return [] } // no OCR text at all
        let cap = exactHits == 0 ? Self.similarHitsAlone : Self.similarHitsAfterExact
        return try hitRows(match: Self.similarQuery(parts, anyTerm: anyTerm, terms: terms), notebookID: notebookID,
                           limit: min(room, cap), similar: true, seen: &seen)
    }

    /// Runs one MATCH and turns the rows into hits, skipping rows in `seen` and adding the rest to it.
    /// `similar`: OCR rows only, with matches in the hidden alternates too. `source`: only rows of that source.
    private func hitRows(match: String, notebookID: UUID?, limit: Int, similar: Bool, source only: SearchSource? = nil,
                         seen: inout Set<Int64>) throws -> [SearchHit] {
        var hits: [SearchHit] = []
        var found = seen
        let sql = """
            SELECT d.id, d.notebook, d.page, d.source, d.rects, snippet(entries, 0, char(1), char(2), '…', 12),
                   highlight(entries, 0, char(1), char(2)), highlight(entries, 1, char(1), char(2))
            FROM entries JOIN docs d ON d.id = entries.rowid
            WHERE entries MATCH ?1 AND (?2 IS NULL OR d.notebook = ?2) AND (?4 = 0 OR d.source IN ('handwriting', 'pdf'))
                  AND (?5 IS NULL OR d.source = ?5)
            ORDER BY rank LIMIT ?3
            """
        try run(sql, [match, notebookID?.uuidString, limit + seen.count, similar ? 1 : 0, only?.rawValue]) { s in
            guard hits.count < limit, found.insert(sqlite3_column_int64(s, 0)).inserted,
                  let notebook = Self.uuid(s, 1),
                  let source = Self.text(s, 3).flatMap(SearchSource.init) else { return }
            let rects = Self.rects(s, 4)
            let shown = Self.text(s, 6) ?? ""
            let inText = Self.matchedWords(shown)
            let inAlternates = similar ? Self.matchedWords(Self.text(s, 7) ?? "") : []
            let matched = source.hasWordBoxes ? Set(inText).union(inAlternates).sorted() : []
            let matchRects = matched.filter { $0 < rects.count }.map { rects[$0] }
            // Only alternates matched: FTS has nothing to mark in the shown text, so mark the words in those slots.
            let excerpt = inText.isEmpty && !inAlternates.isEmpty
                ? Self.snippet(shown, marking: inAlternates) : Self.attributed(Self.text(s, 5) ?? "")
            hits.append(SearchHit(notebookID: notebook, pageID: Self.uuid(s, 2), source: source,
                                  snippet: excerpt, matchRects: matchRects, isSimilar: similar))
        }
        seen = found
        return hits
    }

    /// How many words of one query are expanded with similar terms.
    static let similarWordsPerQuery = 8

    /// The loose query for similar hits. Each word may match as typed (prefix) in the text or the alternates, or,
    /// with `terms`, as one of the OCR terms close to it. Quoted phrases stay exact and only match the shown text.
    private static func similarQuery(_ parts: [QueryPart], anyTerm: Bool, terms: SimilarTerms?) -> String {
        var groups: [String] = []
        var expanded = 0
        for part in parts {
            switch part {
            case .phrase(let phrase):
                groups.append("{text} : \"\(phrase)\"")
            case .word(let word):
                // Only the first few words get similar terms: a long pasted query would hold the lock for every one.
                expanded += 1
                let close = expanded <= similarWordsPerQuery ? terms?.similar(to: word) ?? [] : []
                let options = ["\"\(word)\"*"] + close.map { "\"\($0)\"" }
                groups.append("(" + options.joined(separator: " OR ") + ")")
            }
        }
        return groups.joined(separator: anyTerm ? " OR " : " AND ")
    }

    /// Every word indexed for one page, per source, in stored order (reading order for OCR and typed text).
    /// Used by AI retrieval, cards from highlights and spellcheck. Boxes are rounded to half points.
    public func words(notebookID: UUID, pageID: UUID) throws -> [SearchSource: [IndexedWord]] {
        var out: [SearchSource: [IndexedWord]] = [:]
        try lock.withLock {
            try run("""
                SELECT d.source, d.rects, e.text FROM docs d JOIN entries e ON e.rowid = d.id
                WHERE d.notebook = ?1 AND d.page = ?2
                """, [notebookID.uuidString, pageID.uuidString]) { s in
                guard let source = Self.text(s, 0).flatMap(SearchSource.init) else { return }
                let rects = Self.rects(s, 1)
                // Words were joined by single spaces and hold no whitespace (see `upsert`).
                let texts = (Self.text(s, 2) ?? "").split(separator: " ")
                out[source] = texts.enumerated().map { i, t in IndexedWord(text: String(t), rect: i < rects.count ? rects[i] : .zero) }
            }
        }
        return out
    }

    /// Every notebook → pages whose text matches (smart folders' text rule); a title-only hit maps to an empty set.
    /// No limit, unlike `search`: a very short prefix over a big library can take tens of ms, so call it off-main.
    public func matchingPages(query: String) throws -> [UUID: Set<UUID>] {
        guard let fts = Self.ftsQuery(query) else { return [:] }
        var out: [UUID: Set<UUID>] = [:]
        try lock.withLock {
            // The shown text only: smart folders stay exact.
            try run("SELECT DISTINCT d.notebook, d.page FROM entries JOIN docs d ON d.id = entries.rowid WHERE entries MATCH ?1",
                    ["{text} : (\(fts))"]) { s in
                guard let notebook = Self.uuid(s, 0) else { return }
                out[notebook, default: []].formUnion([Self.uuid(s, 1)].compactMap(\.self))
            }
        }
        return out
    }

    /// One piece of a parsed query: a word (matched as a prefix) or a quoted phrase (matched exactly).
    enum QueryPart: Equatable {
        case word(String)
        case phrase(String)

        var isWord: Bool {
            if case .word = self { true } else { false }
        }
    }

    /// Splits what the user typed into words and quoted phrases (straight or curly quotes; an unclosed quote
    /// runs to the end). Pieces with no letters or digits are dropped.
    static func queryParts(_ text: String) -> [QueryPart] {
        // Control characters become spaces: FTS5 stops reading a query at NUL, leaving a quote unclosed.
        let normalized = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            switch scalar {
            case "“", "”", "„", "‟": "\""
            default: scalar.properties.generalCategory == .control ? " " : scalar
            }
        }))
        var parts: [QueryPart] = []
        for (i, chunk) in normalized.split(separator: "\"", omittingEmptySubsequences: false).enumerated() {
            let searchable = { (s: Substring) in s.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) } }
            if i % 2 == 1 {
                if searchable(chunk) { parts.append(.phrase(String(chunk))) }
            } else {
                for term in chunk.split(whereSeparator: \.isWhitespace) where searchable(term) { parts.append(.word(String(term))) }
            }
        }
        return parts
    }

    /// Turns what the user typed into a safe FTS5 query. Every whitespace-separated term becomes a quoted
    /// prefix match (`"term"*`), so operators (`AND`, `-`, `*`, `NEAR`) are plain text. Text in double quotes
    /// (straight or curly; an unclosed quote runs to the end) is an exact phrase. Terms with no letters or
    /// digits are dropped. nil when nothing searchable is left. `anyTerm` joins the parts with OR instead of AND.
    static func ftsQuery(_ text: String, anyTerm: Bool = false) -> String? {
        ftsQuery(queryParts(text), anyTerm: anyTerm)
    }

    static func ftsQuery(_ parts: [QueryPart], anyTerm: Bool) -> String? {
        let pieces = parts.map { part in
            switch part {
            case .word(let word): "\"\(word)\"*"
            case .phrase(let phrase): "\"\(phrase)\""
            }
        }
        return pieces.isEmpty ? nil : pieces.joined(separator: anyTerm ? " OR " : " ")
    }

    /// Whitespace and control characters removed, so a word never splits into two slots.
    private static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
        }))
    }

    /// The word boxes blob of column `column`: 4 Int16 per word, in half points. Copied out, since SQLite doesn't
    /// promise the blob is aligned for Int16.
    private static func rects(_ stmt: OpaquePointer, _ column: Int32) -> [CGRect] {
        let count = Int(sqlite3_column_bytes(stmt, column)) / 8
        guard let blob = sqlite3_column_blob(stmt, column) else { return [] }
        let raw = UnsafeRawBufferPointer(start: blob, count: count * 8)
        func points(_ value: Int) -> CGFloat {
            CGFloat(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: value * 2, as: Int16.self))) * 0.5
        }
        return (0..<count).map { word in
            CGRect(x: points(word * 4), y: points(word * 4 + 1), width: points(word * 4 + 2), height: points(word * 4 + 3))
        }
    }

    /// Indices of the words inside highlight() markers. Word i follows the i-th space.
    static func matchedWords(_ highlighted: String) -> [Int] {
        var word = 0, inMatch = false, out: [Int] = []
        for scalar in highlighted.unicodeScalars {
            switch scalar {
            case "\u{1}": inMatch = true
            case "\u{2}": inMatch = false
            case " ": word += 1
            default: if inMatch, out.last != word { out.append(word) }
            }
        }
        return out
    }

    /// About 12 words of `text` (words joined by single spaces) around the first of `marked`, those words in bold.
    static func snippet(_ text: String, marking marked: [Int]) -> AttributedString {
        let words = text.split(separator: " ", omittingEmptySubsequences: false)
        guard let first = marked.first, first < words.count else { return AttributedString(text) }
        let size = 12
        let start = max(0, min(first - size / 3, words.count - size))
        let end = min(words.count, start + size)
        var out = AttributedString(start > 0 ? "…" : "")
        for i in start..<end {
            if i > start { out += AttributedString(" ") }
            var word = AttributedString(String(words[i]))
            if marked.contains(i) { word.inlinePresentationIntent = .stronglyEmphasized }
            out += word
        }
        if end < words.count { out += AttributedString("…") }
        return out
    }

    static func attributed(_ marked: String) -> AttributedString {
        var out = AttributedString()
        for (i, part) in marked.split(separator: "\u{1}", omittingEmptySubsequences: false).enumerated() {
            let pieces = part.split(separator: "\u{2}", maxSplits: 1, omittingEmptySubsequences: false)
            if i > 0, let match = pieces.first {
                var bold = AttributedString(match)
                bold.inlinePresentationIntent = .stronglyEmphasized
                out += bold
                if pieces.count > 1 { out += AttributedString(pieces[1]) }
            } else {
                out += AttributedString(part)
            }
        }
        return out
    }

    // MARK: SQLite

    private func error() -> SearchIndexError {
        SearchIndexError(code: sqlite3_errcode(db), description: String(cString: sqlite3_errmsg(db)))
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error() }
    }

    private func transaction(_ body: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        uncommittedTerms = []
        do { try body(); try run("COMMIT") } catch {
            try? run("ROLLBACK")
            uncommittedTerms = [] // the rolled-back write never reaches the in-memory terms
            throw error
        }
        for change in uncommittedTerms { if change.present { terms.insert(change.term) } else { terms.remove(change.term) } }
        uncommittedTerms = []
    }

    private func preparedStatement(_ sql: String) throws -> OpaquePointer {
        guard db != nil else { throw SearchIndexError(code: SQLITE_CANTOPEN, description: "the index is closed") }
        if let cached = stmtCache[sql] { return cached }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw error() }
        stmtCache[sql] = stmt
        return stmt
    }

    /// Binds `args` (String, Int, Data or nil) to ?1, ?2, … of `sql` and calls `row` for each result row.
    private func run(_ sql: String, _ args: [Any?] = [], row: (OpaquePointer) throws -> Void = { _ in }) throws {
        let stmt = try preparedStatement(sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bind(stmt, args)
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return
            case SQLITE_ROW: try row(stmt)
            default: throw error()
            }
        }
    }

    private func bind(_ stmt: OpaquePointer, _ args: [Any?]) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() {
            let n = Int32(i + 1)
            switch arg {
            case let s as String: sqlite3_bind_text(stmt, n, s, -1, transient)
            case let v as Int: sqlite3_bind_int64(stmt, n, Int64(v))
            case let d as Data: d.withUnsafeBytes { _ = sqlite3_bind_blob(stmt, n, $0.baseAddress, Int32($0.count), transient) }
            default: sqlite3_bind_null(stmt, n)
            }
        }
    }

    /// The bytes of a BLOB column, empty for NULL.
    private static func blob(_ stmt: OpaquePointer, _ column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(stmt, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, column)))
    }

    private static func uuid(_ stmt: OpaquePointer, _ column: Int32) -> UUID? { text(stmt, column).flatMap(UUID.init) }

    private static func text(_ stmt: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(stmt, column).map { String(cString: $0) }
    }
}
