import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// Deterministic RNG for seeded tests.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func syncRoot() -> URL { testTempURL("MarginSyncTests") }

/// Every temp file of this test process is in this folder, which goes away when the process ends: no test has to clean
/// up. Folders of runs that were killed go after 30 minutes without a new file.
private let testRunFolder: URL = {
    let fm = FileManager.default, tmp = fm.temporaryDirectory, cutoff = Date.now.addingTimeInterval(-1800)
    for url in (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    where url.lastPathComponent.hasPrefix("Margin") || url.lastPathComponent.hasPrefix("margin-") {
        if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date < cutoff {
            try? fm.removeItem(at: url)
        }
    }
    let folder = tmp.appending(path: "MarginTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    atexit { try? FileManager.default.removeItem(at: testRunFolder) }
    return folder
}()

/// A fresh temp path for a test. Nothing is there yet.
func testTempURL(_ prefix: String, suffix: String = "", isDirectory: Bool = true) -> URL {
    testRunFolder.appending(path: "\(prefix)-\(UUID().uuidString)\(suffix)", directoryHint: isDirectory ? .isDirectory : .notDirectory)
}

/// Changes the version byte of the library index, as if another version of the app had written it.
func setIndexVersion(_ version: UInt8, _ root: URL) throws {
    let url = root.appending(path: "index.bin")
    var data = try Data(contentsOf: url)
    #expect(data[LibraryIndex.magic.utf8.count] == LibraryIndex.version)
    data[LibraryIndex.magic.utf8.count] = version
    try data.write(to: url)
}

/// A loaded store, on a fresh temporary root unless one is given (as after a relaunch).
@MainActor
func freshStore(_ root: URL = syncRoot(), now: @escaping @Sendable () -> UInt64 = SyncTracker.wallMillis, gc: Bool = false) throws -> LibraryStore {
    let store = LibraryStore(rootURL: root, now: now, gc: gc)
    try store.load()
    return store
}

extension LibraryStore {
    /// A new notebook with one blank page, open, and that page.
    func newNotebook(_ title: String = "Notes") throws -> (doc: NotebookDocument, page: PageInfo.ID) {
        let doc = try openNotebook(createNotebook(title: title, coverColor: .black).id)
        return (doc, doc.notebook.pages[0].id)
    }

    /// A new notebook with `pages` pages and one stroke on each, saved.
    func inkedNotebook(_ title: String = "Notes", pages: Int) throws -> NotebookDocument {
        let doc = try newNotebook(title).doc
        for _ in 1..<pages { try doc.addPage() }
        for (i, page) in doc.notebook.pages.enumerated() { try doc.apply(.add([inkStroke(Float(10 * i))]), to: page.id) }
        try doc.save()
        return doc
    }
}

/// A text box across the top of a page.
func typedText(_ text: String, y: CGFloat = 0) -> CanvasElement {
    .text(TextElement(frame: CGRect(x: 0, y: y, width: 400, height: 40), text: text))
}

extension NotebookDocument {
    /// Adds a text box to `page` (the first one unless given) and saves.
    func type(_ text: String, on page: UUID? = nil) throws {
        try apply(.add([typedText(text)]), to: page ?? notebook.pages[0].id)
        try save()
    }
}

/// The (done, total) pairs a progress callback reported.
final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[Int]] = []
    func append(_ done: Int, _ total: Int) { lock.withLock { log.append([done, total]) } }
    var values: [[Int]] { lock.withLock { log } }
}

/// A file with other bytes in its place, or nothing, until `repair`. The original is moved aside rather than
/// rewritten: a delta file only applies to a base with the same inode and mtime.
struct DamagedFile {
    let url: URL
    private let aside: URL

    init(_ url: URL, with bytes: Data? = Data("damaged".utf8)) throws {
        self.url = url
        aside = url.appendingPathExtension("aside")
        try FileManager.default.moveItem(at: url, to: aside)
        try bytes?.write(to: url)
    }

    /// A folder where the file belongs: nothing can write it, not even root, as on a full disk.
    static func blocked(_ url: URL) throws -> DamagedFile {
        let file = try DamagedFile(url, with: nil)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return file
    }

    func repair() throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: aside, to: url)
    }
}

/// Lets other tasks run (a save writes real files) until `condition` holds, for up to 20 s. Time in which other tests
/// keep all threads busy doesn't count: in a full run on a loaded Mac that alone can take longer. So time is counted
/// by an empty task that goes through the background threads again and again, behind the save that waits for them; one
/// round counts for at most 50 ms.
@MainActor func eventually(_ condition: () throws -> Bool) async rethrows -> Bool {
    // Between checks, or the loop keeps a core busy. Not `Task.sleep`: waking up may need a background thread, and other
    // tests can hold them all.
    func pause() { Thread.sleep(forTimeInterval: 0.0005) }
    @MainActor final class Round { var done = true }
    let round = Round()
    var waited = Duration.zero, last = ContinuousClock.now
    while try !condition() {
        guard waited < .seconds(20) else { return false }
        if round.done {
            let now = ContinuousClock.now
            waited += min(last.duration(to: now), .milliseconds(50))
            last = now
            round.done = false
            Task.detached(priority: .utility) { await MainActor.run { round.done = true } }
        }
        pause()
        await Task.yield()
    }
    return true
}

/// Holds the writer's thread at a step until opened, and counts the visits. It gives up after 10 s, so that something
/// waiting for the held save fails the test (`timedOut`) instead of hanging it.
final class Gate: @unchecked Sendable {
    private let lock = NSCondition()
    private var isOpen = false, visits = 0, gaveUp = false
    var count: Int { lock.withLock { visits } }
    var reached: Bool { count > 0 }
    var timedOut: Bool { lock.withLock { gaveUp } }
    func open() { lock.withLock { isOpen = true; lock.broadcast() } }
    func pass() {
        lock.withLock {
            visits += 1
            let limit = Date.now + 10
            while !isOpen { if !lock.wait(until: limit) { gaveUp = true; return } }
        }
    }
}

extension LibraryStore {
    /// One indexing pass over the library, as the app runs it. Returns whether anything was indexed.
    @discardableResult
    func index(with worker: SearchWorker, _ summaries: [NotebookSummary]? = nil) async throws -> Bool {
        try await worker.reconcile(root: rootURL, summaries: summaries ?? notebooks) { _, _ in }
    }
}

extension SearchWorker {
    func count(_ query: String) async throws -> Int { try await search(query, notebookID: nil).count }
}

/// Builds the records for `keys` (everything pending unless given) and acknowledges them: a send the server took.
@MainActor func sendAll(_ s: LibraryStore, _ keys: Set<RecordKey>? = nil) throws -> [SyncRecord] {
    let built = s.outgoingRecords(for: keys ?? s.sync.pending)
    s.sync.clearPending(Set(built.keys))
    try s.sync.persist()
    return built.values.compactMap { $0 }
}

/// Opens the notebook, changes it and saves.
@MainActor func edit(_ store: LibraryStore, _ id: UUID, _ change: (NotebookDocument) throws -> Void) throws {
    let doc = try store.openNotebook(id, touch: false)
    try change(doc)
    try doc.save()
}

/// Makes the next launch rebuild the index from the notebooks.
func removeIndex(_ root: URL) {
    try? FileManager.default.removeItem(at: root.appending(path: "index.bin"))
}

/// The JSON object in a file.
func readJSON(_ url: URL) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

func writeJSON(_ object: [String: Any], to url: URL) throws {
    try JSONSerialization.data(withJSONObject: object).write(to: url)
}

/// `value` as JSON that is the same for equal values.
func sortedJSON(_ value: some Encodable) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(value)
}

/// Milliseconds, for benchmarks.
func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }

func inkStroke(_ x: Float = 0, points: Int = 3, id: UUID = UUID(), color: ColorRGBA = .black) -> CanvasElement {
    .stroke(Stroke(id: id, tool: .pen, color: color, width: 2,
                   points: (0..<points).map { StrokePoint(x: x + Float($0), y: Float($0), timeOffset: Float($0) * 0.01) }))
}

/// A mutable wall clock for replicas: skew, drift and backward jumps.
final class FakeTime: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64
    init(_ ms: UInt64) { value = ms }
    var ms: UInt64 {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
    var now: @Sendable () -> UInt64 { { [self] in ms } }
}

let red = ColorRGBA(r: 200, g: 0, b: 0), green = ColorRGBA(r: 0, g: 200, b: 0), blue = ColorRGBA(r: 0, g: 0, b: 200)

/// The element with one thing changed, as an edit would leave it.
extension CanvasElement {
    func moved(by dx: Float) -> CanvasElement {
        switch self {
        case .stroke(var s):
            s.points = s.points.map { var p = $0; p.x += dx; return p }
            return .stroke(s)
        case .text(var t):
            t.frame.origin.x += CGFloat(dx)
            return .text(t)
        default: return self
        }
    }

    func coloured(_ color: ColorRGBA) -> CanvasElement {
        switch self {
        case .stroke(var s):
            s.color = color
            return .stroke(s)
        case .text(var t):
            t.color = color
            return .text(t)
        default: return self
        }
    }
}

/// Place and colour of each element, for a failure message.
func brief(_ elements: [CanvasElement]) -> String {
    elements.map { e -> String in
        if case .stroke(let s) = e { return "stroke x=\(s.points.first?.x ?? -1) n=\(s.points.count) rgb=\(s.color.r),\(s.color.g),\(s.color.b)" }
        if case .text(let t) = e { return "text x=\(t.frame.minX) '\(t.text)' rgb=\(t.color.r),\(t.color.g),\(t.color.b)" }
        return "?"
    }.joined(separator: " | ")
}

/// Two devices with the same notebook (a new one with `ink` on its first page, or `pdf` imported); nothing pending.
/// Returns the first page id.
@MainActor
func twoDevices(ink: [CanvasElement] = [], pdf: Data? = nil, now: @escaping @Sendable () -> UInt64 = SyncTracker.wallMillis,
                nowB: (@Sendable () -> UInt64)? = nil) throws -> (LibraryStore, NotebookDocument, LibraryStore, NotebookDocument, UUID) {
    let sa = try freshStore(now: now), rootB = syncRoot()
    let id = try pdf.map { try sa.importPDF(data: $0, title: "Shared").id } ?? sa.createNotebook(title: "Shared", coverColor: .black).id
    let a = try sa.openNotebook(id), page = a.notebook.pages[0].id
    if !ink.isEmpty {
        try a.apply(.add(ink), to: page)
        try a.save()
    }
    try copyPackage(id, from: sa.rootURL, to: rootB)
    let sb = try freshStore(rootB, now: nowB ?? now)
    sa.sync.clearPending(sa.sync.pending)
    return (sa, a, sb, try sb.openNotebook(id), page)
}

/// `twoDevices` with undo loaded and clocks that move only by `tick`. Each edit helper ticks first.
@MainActor
final class TwoDevices {
    let clock = FakeTime(epoch), clockB: FakeTime, bAhead: UInt64
    var sa: LibraryStore, a: NotebookDocument, sb: LibraryStore, b: NotebookDocument
    let page: UUID, id: UUID

    init(_ ink: [CanvasElement] = [], bAhead: UInt64 = 0) async throws {
        self.bAhead = bAhead
        clockB = FakeTime(epoch + bAhead)
        (sa, a, sb, b, page) = try twoDevices(ink: ink, now: clock.now, nowB: clockB.now)
        id = a.notebook.id
        await a.loadUndo()
        await b.loadUndo()
    }

    /// A moves blue ink (`v1`), makes it green (`v2`), sends that and erases it. `recolouredByB`: B paints it red
    /// just before; that edit has not reached A.
    static func erased(points: Int = 3, recolouredByB: Bool = false) async throws -> (d: TwoDevices, v1: CanvasElement, v2: CanvasElement) {
        let v1 = inkStroke(1, points: points, color: blue), v2 = v1.moved(by: 20).coloured(green)
        let d = try await TwoDevices([v1])
        try d.onA(.update([v2]))
        try d.toB()
        if recolouredByB { try d.onB(.update([v2.coloured(red)])) }
        try d.onA(.remove([v1.id]))
        return (d, v1, v2)
    }

    /// The same, and then A restores the version with `v1`.
    static func erasedAndRestored(points: Int = 3) async throws -> (d: TwoDevices, v1: CanvasElement, v2: CanvasElement) {
        let (d, v1, v2) = try await erased(points: points)
        try d.restore([v1])
        return (d, v1, v2)
    }

    /// For loops over many seeds: a long run would fill the disk before the process ends.
    func deleteLibraries() {
        for store in [sa, sb] { try? FileManager.default.removeItem(at: store.rootURL) }
    }

    /// What A shows on the page.
    var ink: [CanvasElement] { get throws { try a.content(for: page).elements } }

    func expectInk(_ want: [CanvasElement], sourceLocation: SourceLocation = #_sourceLocation) throws {
        let got = try ink
        #expect(got == want, "got \(brief(got)) want \(brief(want))", sourceLocation: sourceLocation)
    }

    func tick() {
        clock.ms += 1000
        clockB.ms = clock.ms + bAhead
    }

    func onA(_ edit: NotebookDocument.PageEdit) throws {
        tick()
        try a.apply(edit, to: page)
    }

    func onB(_ edit: NotebookDocument.PageEdit) throws {
        tick()
        try b.apply(edit, to: page)
    }

    /// A restores a version of the page that held `ink`.
    func restore(_ ink: [CanvasElement]) throws {
        tick()
        try a.restore(page, to: ink, paper: a.notebook.pages[0].paper)
    }

    /// A undoes `count` steps. Returns how many parts each one skipped.
    @discardableResult func undo(_ count: Int = 1) throws -> [Int?] {
        try (0..<count).map { _ in
            tick()
            return try a.undo()?.skipped
        }
    }

    @discardableResult func redo(_ count: Int = 1) throws -> [Int?] {
        try (0..<count).map { _ in
            tick()
            return try a.redo()?.skipped
        }
    }

    func toB() throws { try push(sa, a, into: sb, b) }
    func toA() throws { try push(sb, b, into: sa, a) }

    /// A opens the notebook in a new process. What wasn't saved is gone.
    func relaunch(load: Bool = true) async throws {
        sa = try freshStore(sa.rootURL, now: clock.now)
        a = try sa.openNotebook(id)
        if load { await a.loadUndo() }
    }
}

/// Copies one notebook package into another library root (a second device that already has it).
func copyPackage(_ id: UUID, from a: URL, to b: URL) throws {
    let dst = b.appending(path: "Notebooks", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: a.appending(path: "Notebooks/\(id.uuidString).margin"), to: dst.appending(path: "\(id.uuidString).margin"))
}

/// Builds the records for `keys` from an open document, as the adapter would at send time.
@MainActor
func records(_ keys: Set<RecordKey>, of doc: NotebookDocument) throws -> [RecordKey: SyncRecord?] {
    try RecordMapper.records(for: keys, notebook: doc.notebook, content: { try doc.content(for: $0) }, assetURL: { doc.assetURL($0) },
                             package: doc.packageURL)
}

/// Every key the document's notebook has, sidecar items and their assets included.
@MainActor
func allKeys(_ doc: NotebookDocument) -> Set<RecordKey> {
    RecordMapper.allKeys(notebook: doc.notebook, content: { try doc.content(for: $0) }, package: doc.packageURL)
}

/// Sends everything pending in `from` straight into `to` (no cloud); it is no longer pending. Returns the changed pages.
@MainActor
@discardableResult
func push(_ from: LibraryStore, _ fromDoc: NotebookDocument, into to: LibraryStore, _ toDoc: NotebookDocument) throws -> Set<UUID> {
    let sent = from.sync.pending
    let built = try records(sent, of: fromDoc)
    let values = try built.values.compactMap { $0 }.map(RecordCodec.decode)
    let result = try SyncMerge.apply(values, to: toDoc, tracker: to.sync)
    #expect(result.failed.isEmpty)
    from.sync.clearPending(sent)
    return result.changedPages
}

/// Everything that must converge, as canonical JSON. Local-only dates (modifiedAt, lastOpenedAt) are left out.
@MainActor
func canonicalSnapshot(_ doc: NotebookDocument) throws -> Data {
    struct Snapshot: Encodable {
        var notebook: NotebookState
        var deletedAt: Date?
        var live: [UUID]
        var pages: [PageState]
        var contents: [PageContent]
        /// Sidecar items (ADR-013), sorted by id as stored: without them the convergence checks would not cover sidecars.
        var recordings: [RecordingState]
        var cards: [CardState]
    }
    let n = doc.notebook
    let pages = pageStates(n).values.sorted { UUID.precedes($0.info.id, $1.info.id) }.map { s -> PageState in
        var s = s
        s.info.modifiedAt = .distantPast
        return s
    }
    let contents = try pages.map { try doc.content(for: $0.info.id) }
    let snap = Snapshot(notebook: notebookState(n), deletedAt: n.deletedAt, live: n.pages.map(\.id), pages: pages, contents: contents,
                        recordings: Sidecar.sorted(try Sidecar.read(doc.packageURL)),
                        cards: Sidecar.sorted(try Sidecar.read(doc.packageURL)))
    return try sortedJSON(snap)
}

/// Checks sync rules M1-M5 on the open document (loads every page it knows).
@MainActor
func checkInvariants(_ doc: NotebookDocument, _ label: String = "", sourceLocation: SourceLocation = #_sourceLocation) throws {
    let n = doc.notebook
    guard let ns = n.sync else { Issue.record("no sync \(label)", sourceLocation: sourceLocation); return }
    #expect(n.formatVersion == Notebook.currentFormatVersion, "M4 \(label)", sourceLocation: sourceLocation)
    for s in pageStates(n).values {
        let onTags = Set(s.meta.tags.filter(\.value.on).keys), onLinks = Set(s.meta.links.filter(\.value.on).keys)
        let ids = s.info.links.map(\.id)
        #expect(s.info.tagIDs == onTags && Set(ids) == onLinks && ids.count == onLinks.count, "M5 \(label)", sourceLocation: sourceLocation)
        #expect(zip(ids, ids.dropFirst()).allSatisfy { UUID.precedes($0, $1) }, "M5 link order \(label)", sourceLocation: sourceLocation)
    }
    let liveMeta = ns.pages.filter(\.value.isLive)
    let order = n.pages.map { ($0.id, ns.pages[$0.id]?.order) }
    #expect(Set(n.pages.map(\.id)) == Set(liveMeta.keys) && n.pages.count == liveMeta.count, "M3 live pages \(label)", sourceLocation: sourceLocation)
    #expect(zip(order, order.dropFirst()).allSatisfy { a, b in
        guard let ka = a.1, let kb = b.1 else { return false }
        return keyedLess((ka, a.0), (kb, b.0))
    }, "M3 order \(label)", sourceLocation: sourceLocation)
    #expect(Set(ns.trashedPages.map(\.id)) == Set(ns.pages.keys).subtracting(liveMeta.keys), "M3 trash \(label)", sourceLocation: sourceLocation)
    #expect(n.deletedAt == (ns.isLive ? nil : ns.trashedAt), "derived deletedAt \(label)", sourceLocation: sourceLocation)
    for id in ns.pages.keys {
        let c = try doc.content(for: id)
        guard let ps = c.sync else { Issue.record("page without sync \(label)", sourceLocation: sourceLocation); continue }
        let all = c.elements + ps.removed
        #expect(all.allSatisfy { ps.meta[$0.id] != nil }, "M2 \(label)", sourceLocation: sourceLocation)
        #expect(Set(all.map(\.id)).count == all.count, "no duplicate elements \(label)", sourceLocation: sourceLocation)
        let live = all.filter { ElementState(element: $0, meta: ps.meta[$0.id]!).isLive }
        #expect(Set(live.map(\.id)) == Set(c.elements.map(\.id)), "M1 live set \(label)", sourceLocation: sourceLocation)
        #expect(zip(c.elements, c.elements.dropFirst()).allSatisfy { keyedLess((ps.meta[$0.id]!.z, $0.id), (ps.meta[$1.id]!.z, $1.id)) },
                "M1 order \(label)", sourceLocation: sourceLocation)
    }
}

// End-to-end sync fixtures: replicas that are real LibraryStores, a fake CloudKit in between.

// MARK: Fake cloud

/// A CloudKit stand-in. Every save bumps one change counter, which is also that record's change tag.
/// A save naming a stale tag is refused with the server's record (like CKError.serverRecordChanged).
/// A fetch returns the records changed after a cursor, oldest first.
@MainActor
final class FakeCloud {
    enum SaveResult { case saved(tag: Int), conflict(SyncRecord, tag: Int) }
    private(set) var entries: [RecordKey: (record: SyncRecord, tag: Int)] = [:]
    private(set) var head = 0
    private(set) var conflicts = 0
    /// The server's copies of asset bytes. Like CloudKit, a save uploads the file, so the sender removing its own
    /// copy later (a deleted recording's audio) never takes it from the server. Kept until the temp sweep, since a
    /// replica's parked record may still point at one.
    private lazy var files = testTempURL("MarginFakeCloud")

    func save(_ r: SyncRecord, knownTag: Int?) -> SaveResult {
        if let e = entries[r.key], e.tag != knownTag {
            conflicts += 1
            return .conflict(e.record, tag: e.tag)
        }
        var r = r
        if let src = r.file {
            let dst = files.appending(path: UUID().uuidString)
            try? FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            r.file = (try? FileManager.default.copyItem(at: src, to: dst)) != nil ? dst : src
        }
        head += 1
        entries[r.key] = (r, head)
        return .saved(tag: head)
    }

    /// Deletes are not in the change feed: receivers never act on them (ADR-015).
    func delete(_ key: RecordKey) { entries[key] = nil }

    func changes(after cursor: Int) -> [(key: RecordKey, record: SyncRecord, tag: Int)] {
        entries.filter { $0.value.tag > cursor }.map { ($0.key, $0.value.record, $0.value.tag) }.sorted { $0.tag < $1.tag }
    }
}

/// One device: a library root with its own clock, the open notebook, and the adapter state a real build
/// keeps beside the engine state (last seen change tag per record, fetch cursor). That state survives relaunch.
@MainActor
final class SimReplica {
    let index: Int
    let root: URL
    let time: FakeTime
    let notebookID: UUID
    private(set) var store: LibraryStore
    /// nil while this device doesn't have the notebook (it starts without it and builds it from records).
    private(set) var doc: NotebookDocument!
    var knownTags: [RecordKey: Int] = [:]
    /// Record deletes the last send made (for the op log).
    var lastDeletes: Set<RecordKey> = [], lastSaved: Set<RecordKey> = []
    /// Fetched records the store held (the adapter's inbox), with their tags: retried with every fetch.
    var parked: [RecordKey: (record: SyncRecord, tag: Int)] = [:]
    var cursor = 0
    /// Every page a merge reported in `trashNotices` (fetch and conflict paths).
    var trashNotices: Set<UUID> = []

    /// Tombstone GC switch (`SyncTracker.gcEnabled`), kept across relaunches.
    let gc: Bool

    init(index: Int, root: URL, time: FakeTime, notebookID: UUID, gc: Bool = false) throws {
        self.index = index
        self.root = root
        self.time = time
        self.notebookID = notebookID
        self.gc = gc
        store = try freshStore(root, now: time.now, gc: gc)
        store.keepTestOff = SimReplica.keepTestOff
        try openDoc()
    }

    /// MARGIN_KEEP_OFF=chunk,outstanding,...: parts of the purge keep test turned off, to show the run catches it.
    static let keepTestOff: Set<KeepReason> = Set((ProcessInfo.processInfo.environment["MARGIN_KEEP_OFF"] ?? "")
        .split(separator: ",").compactMap { name in KeepReason.allCases.first { "\($0)" == name } })

    /// Opens the shared notebook once this device has it.
    func openDoc() throws {
        guard doc == nil || doc.isDeleted else { return }
        doc = nil
        guard FileManager.default.fileExists(atPath: Layout.package(root, notebookID).path) else { return }
        doc = try store.openNotebook(notebookID)
        doc.now = { [time] in Date(timeIntervalSince1970: Double(time.ms) / 1000) }   // history follows the replica clock
    }

    /// A new process: unsaved edits are gone unless `saving`.
    func relaunch(saving: Bool) throws {
        if saving { try doc?.save() }
        store = try freshStore(root, now: time.now, gc: gc)
        store.keepTestOff = SimReplica.keepTestOff
        doc = nil
        try openDoc()
    }

    /// Sends through the real port (`outgoingRecords`), in merge order, then the record deletes, like the CloudKit
    /// adapter. A conflict merges the server copy through `applyIncoming` and the key stays pending.
    func portSend(to cloud: FakeCloud, partial: Bool, rng: inout SplitMix64) async throws {
        var keys = store.sync.pending, deletes = store.sync.pendingDeletes
        if partial {
            keys = keys.filter { _ in Bool.random(using: &rng) }
            deletes = deletes.filter { _ in Bool.random(using: &rng) }
        }
        let built = store.outgoingRecords(for: keys)
        var acked: Set<RecordKey> = []
        for key in keys.sorted(by: { $0.kind.rank != $1.kind.rank ? $0.kind.rank < $1.kind.rank : RecordKey.sortsBefore($0, $1) }) {
            guard let entry = built[key] else { continue }   // can't be read now: stays pending
            guard let record = entry else { acked.insert(key); continue }
            switch cloud.save(record, knownTag: knownTags[key]) {
            case .saved(let tag):
                knownTags[key] = tag
                acked.insert(key)
            case .conflict(let server, let tag):
                let result = await store.applyIncoming([server], sliceSize: 50)
                if result.applied.contains(key) { knownTags[key] = tag; parked[key] = nil } else { parked[key] = (server, tag) }
                note(result)
            }
        }
        lastSaved = acked
        store.sync.clearPending(acked)
        for key in deletes { cloud.delete(key); knownTags[key] = nil }
        lastDeletes = deletes
        store.sync.acknowledgeDeletes(deletes)
        try store.sync.persist()
        try openDoc()
    }

    /// Fetches through the real port (`applyIncoming`, in slices): all changes after the cursor, or a prefix
    /// delivered shuffled with duplicates. Then, like the adapter, parked records of zones that can merge now. A held
    /// record is parked and its tag taken only when it merges. The cursor moves only after the merge is saved.
    func portFetch(from cloud: FakeCloud, partial: Bool, sliceSize: Int, rng: inout SplitMix64) async throws {
        let changes = cloud.changes(after: cursor)
        let batch = partial && !changes.isEmpty ? Array(changes.prefix(Int.random(in: 1...changes.count, using: &rng))) : changes
        var delivered = batch.map { ($0.record, $0.tag) }
        if partial && !batch.isEmpty {
            for _ in 0..<Int.random(in: 0...3, using: &rng) { let c = batch.randomElement(using: &rng)!; delivered.append((c.record, c.tag)) }
            delivered.shuffle(using: &rng)
        }
        await merge(delivered, sliceSize: sliceSize)
        await retryParked(all: false, skipping: Set(delivered.map(\.0.key)), sliceSize: sliceSize)
        // Deletes leave no change behind, so a fully delivered feed moves the cursor to the head.
        cursor = batch.count == changes.count ? cloud.head : batch.last!.tag
        if batch.count == changes.count { try store.sync.noteCompleteFetch() }
        try openDoc()
    }

    /// A stale device (ADR-024): fetch everything from the start, prune what the server no longer has, then note the
    /// complete fetch. Returns what the prune dropped.
    /// `brokenOff`: the refetch ends on a zone error after a prefix (maybe none) of the records, like
    /// `.zoneFetchFailed`: what came merges, nothing is pruned, the device stays stale and its cursor stays.
    func refetchIfStale(from cloud: FakeCloud, brokenOff: Int? = nil) async throws -> GCReport? {
        guard store.sync.isStale else { return nil }
        if let n = brokenOff {
            let some = Array(cloud.changes(after: 0).prefix(n))
            await merge(some.map { ($0.record, $0.tag) }, sliceSize: 50)
            try openDoc()
            return nil
        }
        let all = cloud.changes(after: 0)
        await merge(all.map { ($0.record, $0.tag) }, sliceSize: 50)
        await retryParked(all: false, skipping: Set(all.map(\.key)))
        let report = try store.pruneAfterFullRefetch(serverKeys: Set(cloud.entries.keys))
        recovered.merge(report.recovered) { a, _ in a }
        cursor = cloud.head
        try store.sync.noteCompleteFetch()
        try openDoc()
        return report
    }

    /// `SyncCoordinator.retryInbox`: every parked record (`all`, at start), or those of zones the store can merge now
    /// or whose parked Notebook record can be built now, minus what the fetch just brought.
    func retryParked(all: Bool, skipping: Set<RecordKey> = [], sliceSize: Int = 50) async {
        let buildable = store.purgeListUnreadable ? [] : Set(parked.keys.filter { $0.kind == .notebook }.map(\.zone))
        let retry = parked.filter { k, _ in !skipping.contains(k) && (all || buildable.contains(k.zone) || store.isResolvable(zone: k.zone)) }
        await merge(retry.values.map { ($0.record, $0.tag) }, sliceSize: sliceSize)
    }

    private func merge(_ delivered: [(SyncRecord, Int)], sliceSize: Int) async {
        guard !delivered.isEmpty else { return }
        let result = await store.applyIncoming(delivered.map(\.0), sliceSize: sliceSize)
        for (record, tag) in delivered {
            if result.held[record.key] != nil {
                if (parked[record.key]?.tag ?? 0) <= tag { parked[record.key] = (record, tag) }
            } else {
                parked[record.key] = nil
                knownTags[record.key] = max(knownTags[record.key] ?? 0, tag)
            }
        }
        note(result)
    }

    /// Every merge result, for the oracles: trash notices of the shared notebook, purges and recovered copies.
    var recovered: [UUID: UUID] = [:]
    private func note(_ result: IncomingResult) {
        trashNotices.formUnion(result.trashNotices[notebookID] ?? [])
        recovered.merge(result.recovered) { a, _ in a }
    }

    /// Saves, then sends everything pending. Every record must merge.
    func send(to cloud: FakeCloud, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        var rng = SplitMix64(seed: 0)   // used only for partial sends
        try doc.save()
        try await portSend(to: cloud, partial: false, rng: &rng)
        #expect(parked.isEmpty, "records that did not merge", sourceLocation: sourceLocation)
    }

    /// Fetches everything new. Every record must merge.
    func fetch(from cloud: FakeCloud, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        var rng = SplitMix64(seed: 0)
        try await portFetch(from: cloud, partial: false, sliceSize: 50, rng: &rng)
        #expect(parked.isEmpty, "records that did not merge", sourceLocation: sourceLocation)
    }
}

/// Every replica sends, then every replica fetches. Edits made on several of them at once need two rounds: a refused
/// save goes again, joined with the server's copy.
@MainActor
func exchange(_ reps: [SimReplica], through cloud: FakeCloud, rounds: Int = 2) async throws {
    for _ in 0..<rounds {
        for r in reps { try await r.send(to: cloud) }
        for r in reps { try await r.fetch(from: cloud) }
    }
}

/// Every element id a document holds (live and tombstoned), the live ones, and every page id (live and trashed).
struct HeldIDs {
    var all: Set<UUID> = []
    var live: Set<UUID> = []
    var pages: Set<UUID> = []
}

@MainActor
func heldIDs(_ doc: NotebookDocument) throws -> HeldIDs {
    var out = HeldIDs()
    for id in doc.notebook.sync?.pages.keys ?? [UUID: PageMeta]().keys {
        out.pages.insert(id)
        let c = try doc.content(for: id)
        for e in c.elements { out.all.insert(e.id); out.live.insert(e.id) }
        for e in c.sync?.removed ?? [] { out.all.insert(e.id) }
    }
    return out
}

func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

/// A shared notebook (three pages) in a pristine root, and `count` replicas that each start from a copy of it.
@MainActor
func replicas(_ count: Int, clocks: [UInt64], empty: Set<Int> = [], gc: Bool = false) throws -> (id: UUID, reps: [SimReplica], pristine: URL) {
    let pristine = syncRoot()
    let origin = try freshStore(pristine, now: FakeTime(epoch - 86_400_000).now)   // a day before the replicas' clocks
    let id = try origin.createNotebook(title: "Shared", coverColor: .black).id
    let base = try origin.openNotebook(id, touch: false)
    try base.addPage()
    try base.addPage()
    try base.save()
    let reps = try (0..<count).map { i in
        let root = syncRoot()
        if !empty.contains(i) { try copyPackage(id, from: pristine, to: root) }
        return try SimReplica(index: i, root: root, time: FakeTime(clocks[i]), notebookID: id, gc: gc)
    }
    // First upload: the origin device sends everything it has.
    reps[0].store.sync.markPending(allKeys(reps[0].doc))
    return (id, reps, pristine)
}

let epoch: UInt64 = 1_700_000_000_000

extension NotebookDocument {
    var undoStack: [UndoOp] { undoSteps.map(\.op) }
    var redoStack: [UndoOp] { redoSteps.map(\.op) }

    /// What undo.json should hold: the newest undo steps first, then redo, within `undoFileBudget`.
    func undoFile() -> UndoFile {
        var budget = undoFileBudget
        func fit(_ ops: [UndoOp]) -> [UndoOp] {
            var kept: [UndoOp] = []
            for op in ops.reversed() where op.estimatedBytes <= budget {
                budget -= op.estimatedBytes
                kept.append(op.stored)
            }
            return kept.reversed()
        }
        let undo = fit(undoStack)
        return UndoFile(notebook: notebook.id, undo: undo, redo: fit(redoStack))
    }
}
