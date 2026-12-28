import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Milestone M5 page history (ADR-009, docs/history.md).

extension NotebookDocument {
    /// GC every page's history now.
    func compactHistory(now: Date, calendar: Calendar) async {
        try? await saveInBackground()
        let writer = writer, package = packageURL
        let trashed = (notebook.sync?.pages ?? [:]).compactMapValues(\.trashedAt)
        await Task.detached { writer.compact(package: package, now: now, calendar: calendar, trashedAt: trashed) }.value
    }
}

/// A fake document clock. Starts at a fixed date and only moves when told to.
@MainActor
final class FakeClock {
    var now: Date
    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) { now = start }
    func advance(_ s: TimeInterval) { now += s }
}

@MainActor
private struct Fixture {
    let root: URL
    var store: LibraryStore
    var doc: NotebookDocument
    let clock: FakeClock
    let id: UUID
    var page: UUID { doc.notebook.pages[0].id }

    init(clock: FakeClock = FakeClock()) throws {
        root = syncRoot()
        self.clock = clock
        store = try freshStore(root)
        id = try store.createNotebook(title: "H", coverColor: .black).id
        doc = try store.openNotebook(id)
        doc.now = { [clock] in clock.now }
    }

    /// A new process on the same root: fresh store, document, writer and memo.
    mutating func relaunch() throws {
        store = try freshStore(root)
        doc = try store.openNotebook(id)
        doc.now = { [clock] in clock.now }
    }

    /// Applies the edit to the first page and saves.
    func save(_ edit: NotebookDocument.PageEdit) throws {
        try doc.apply(edit, to: page)
        try doc.save()
    }

    /// The same with a routine save, which also cleans up history when that is due.
    func autosave(_ edit: NotebookDocument.PageEdit) async throws {
        try doc.apply(edit, to: page)
        try await doc.saveInBackground()
    }

    /// The newest version of the first page made for `reason`.
    func version(_ reason: VersionReason) async throws -> PageVersion {
        try #require(await doc.versions(of: page).first { $0.reason == reason })
    }

    func isWhole(_ v: PageVersion, _ ink: [CanvasElement]) async throws -> Bool {
        let content = try await doc.content(of: v)
        return content.missing == 0 && content.elements == ink
    }

    /// The ink in the page file.
    func inkOnDisk() throws -> [CanvasElement] {
        try NotebookDocument.readContent(at: Layout.pageFile(doc.packageURL, page), pageID: page).elements
    }

    /// Pack names, oldest first.
    func packs() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: historyDir.path).filter { $0.hasSuffix(".pack") }.sorted()
    }

    /// While locked, no history file can be written.
    func lockHistory(_ locked: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: locked ? 0o555 : 0o755], ofItemAtPath: historyDir.path)
    }

    var versionsFile: URL { historyDir.appending(path: "versions.json") }
    var historyDir: URL { NotebookWriter.historyDir(doc.packageURL, page) }

    func historyBytes() -> Int { bytes(under: doc.packageURL.appending(path: "history")) }
    func packageBytes() -> Int { bytes(under: doc.packageURL) }
}

private func bytes(under url: URL) -> Int {
    guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
    return e.compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } }.reduce(0, +)
}

// MARK: Which version is on the page

@MainActor
@Test func onlyTheVersionThatIsOnThePageCountsAsCurrent() async throws {
    let clock = FakeClock(), f = try Fixture(clock: clock)
    func text(_ s: String) -> CanvasElement { .text(TextElement(frame: CGRect(x: 0, y: 0, width: 50, height: 20), text: s, fontSize: 12)) }
    try f.save(.add([text("one")]))
    clock.advance(3600)
    try f.save(.add([text("two")]))
    f.doc.checkpoint()
    func shown() async throws -> [Bool] {
        var out: [Bool] = []
        for v in await f.doc.versions(of: f.page) { out.append(await f.doc.shows(try await f.doc.content(of: v), on: f.page)) }
        return out
    }
    let before = try await shown()
    #expect(before.count > 1 && before[0] && !before.dropFirst().contains(true), "\(before)")

    // An older version that was brought back is on the page, although a newer one is listed above it.
    let old = try #require(await f.doc.versions(of: f.page).first { $0.elementCount == 1 })
    clock.advance(60)
    try await f.doc.restore(old)
    #expect(await f.doc.shows(try await f.doc.content(of: old), on: f.page))
    try f.doc.setPaper(PaperStyle(pattern: .music), for: f.page)
    #expect(!(await f.doc.shows(try await f.doc.content(of: old), on: f.page)), "the paper changed")
}

@Test func versionsOfTheSameMinuteShowSeconds() throws {
    let start = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 17, minute: 35, second: 1)))
    let versions = [0, 20, 120, 86_400].map { PageVersion(id: UUID(), pageID: UUID(), at: start + Double($0), reason: .pause, elementCount: 1) }
    let times = PageVersion.times(versions)
    #expect(times.count == 4)
    #expect(times[versions[0].id] == versions[0].at.formatted(date: .omitted, time: .standard))
    #expect(times[versions[0].id] != times[versions[1].id])
    for v in versions[2...] { #expect(times[v.id] == v.at.formatted(date: .omitted, time: .shortened)) }
}

// MARK: Blobs and packs

@Test func blobRoundTripsAndRefsFollowBytesNotEquality() throws {
    let nan = CanvasElement.stroke(Stroke(tool: .highlighter, color: .highlighterYellow, width: 3,
                                          points: [StrokePoint(x: .nan, y: 1), StrokePoint(x: 2, y: 3, pressure: 0.5)], penStyle: .brush))
    let zero = CanvasElement.stroke(Stroke(tool: .pencil, color: .black, width: 1, points: [StrokePoint(x: 0, y: 0)]))
    guard case .stroke(var negative) = zero else { return }
    negative.points[0].x = -0.0
    let text = CanvasElement.text(TextElement(frame: CGRect(x: 1, y: 2, width: 3, height: 4), text: "héllo 👋", fontSize: 21, color: .white))
    let image = CanvasElement.image(ImageElement(frame: CGRect(x: -1, y: 0, width: 10, height: 10), assetID: "abc123"))
    for e in [nan, zero, text, image] {
        let blob = ElementBlob.encode(e)
        #expect(ElementBlob.ref(e) == Ref(of: blob), "the in-place hash equals the hash of the blob")
        let back = try ElementBlob.decode(blob)
        #expect(ElementBlob.encode(back) == blob)
        #expect(ElementBlob.same(e, back))
    }
    let nanCopy = try ElementBlob.decode(ElementBlob.encode(nan))
    #expect(nan != nanCopy, "NaN is never == to itself")
    #expect(ElementBlob.same(nan, nanCopy), "but it is the same value")
    #expect(zero == .stroke(negative), "-0 == +0")
    #expect(!ElementBlob.same(zero, .stroke(negative)), "but the bytes differ")
    #expect(throws: (any Error).self) { try ElementBlob.decode(Data([2, 0])) }

    let blobs = [nan, text].map { (ref: ElementBlob.ref($0), kind: UInt8(0), data: ElementBlob.encode($0)) }
    let pack = try Pack.encode(blobs)
    let toc = try Pack.toc(pack)
    let payload = try Pack.payload(pack)
    for b in blobs {
        let e = try #require(toc.entries[b.ref])
        #expect(payload[e.offset..<e.offset + e.length] == b.data)
    }
    #expect(throws: (any Error).self) { try Pack.payload(pack.dropLast()) }
}

@Test func chunkBoundariesComeFromTheRefs() {
    let refs = (0..<2_000).map { _ in Ref(hi: .random(in: 0...UInt64.max), lo: .random(in: 0...UInt64.max)) }
    let chunks = HistoryFormat.chunks(refs)
    #expect(chunks.flatMap(HistoryFormat.refs(inChunk:)) == refs)
    #expect(chunks.allSatisfy { $0.count <= 256 * 16 })
    // Appending changes only the tail chunk.
    let more = HistoryFormat.chunks(refs + [Ref(hi: 1, lo: 2)])
    #expect(Array(more.prefix(chunks.count - 1)) == Array(chunks.dropLast()))
}

// MARK: Benchmarks

@Test @MainActor func benchCaptureAndReadA5kStrokePage() async throws {
    var f = try Fixture()
    try f.save(.add((0..<5_000).map { inkStroke(Float($0), points: 100) }))
    try f.relaunch()   // cold: no memo, no clocks
    _ = try f.doc.content(for: f.page)

    var mark = ContinuousClock.now, history = Duration.zero
    f.doc.writer.fault = { step in if step == .afterBeforeRecords { history = ContinuousClock.now - mark } }
    func timedSave() throws -> Double { mark = .now; try f.doc.save(); return ms(history) }

    try f.doc.apply(.add([inkStroke(1)]), to: f.page)
    let cold = try timedSave()
    f.clock.advance(120)
    try f.doc.apply(.add([inkStroke(2)]), to: f.page)   // .pause: warm memo
    let warm = try timedSave()
    let strokes = try f.doc.content(for: f.page).elements
    try f.doc.apply(.update(strokes[100..<120].map { $0.moved(by: 3) }), to: f.page)   // no capture, 20 values leave the file
    let move = try timedSave()

    // The off-main work behind `versions` and `content(of:)`, without the actor hops (parallel tests make those noisy).
    let versions = await f.doc.versions(of: f.page)
    var start = ContinuousClock.now
    _ = f.doc.writer.records(f.page, package: f.doc.packageURL)
    let list = ContinuousClock.now - start
    start = .now
    _ = try f.doc.writer.versionContent(f.page, id: versions[1].id, package: f.doc.packageURL)
    let read = ContinuousClock.now - start
    let content = try await f.doc.content(of: versions[1])
    print("[bench] history, 5k strokes x 100 points: cold first capture \(cold) ms (target 50), warm capture \(warm) ms (target 5), "
          + "20-stroke move \(move) ms (target 5), versions \(ms(list)) ms (target 5), content(of:) \(ms(read)) ms (target 50)")
    #expect(versions.map(\.reason) == [.pause, .baseline, .baseline])
    #expect(content.missing == 0 && content.elements.count == 5_000)
    // Debug bounds under a parallel suite. Warm and move already miss their 5 ms targets in debug (docs/history.md).
    #expect(cold < 150 && warm < 50 && move < 40 && ms(list) < 5 && ms(read) < 50)
}

// MARK: Replicas

/// Two replicas of one notebook (A has everything pending, as the first uploader); B's clock is `bAhead` ms ahead.
@MainActor
private func pair(bAhead: UInt64 = 0) throws -> (a: SimReplica, b: SimReplica) {
    let reps = try replicas(2, clocks: [epoch, epoch + bAhead]).reps
    return (reps[0], reps[1])
}

// MARK: Restore

@Test @MainActor func restoreIsOneUndoableStepThatKeepsNewerWorkAndSyncs() async throws {
    let (a, b) = try pair()
    let clock = FakeClock(), cloud = FakeCloud()
    a.doc.now = { clock.now }
    let p = a.doc.notebook.pages[0].id
    let (sa, sb, sc) = (inkStroke(0), inkStroke(10), inkStroke(20))
    func elements(_ r: SimReplica) throws -> [CanvasElement] { try r.doc.content(for: p).elements }

    try a.doc.apply(.add([sa, sb, sc]), to: p)
    try await a.send(to: cloud)
    try await b.fetch(from: cloud)
    clock.advance(120)
    try a.doc.apply(.remove([sb.id]), to: p)   // .pause keeps [A, B, C]
    try a.doc.apply(.update([sc.moved(by: 5)]), to: p)
    try a.doc.apply(.add([inkStroke(30)]), to: p)
    let v1 = try #require(await a.doc.versions(of: p).first { $0.reason == .pause })
    #expect(try await a.doc.content(of: v1).elements == [sa, sb, sc])

    // Newer work that never reached disk, then the restore: the pinned version must hold it.
    try a.doc.apply(.update([sc.moved(by: 9)]), to: p)
    try a.doc.apply(.add([inkStroke(40)]), to: p)
    let pre = try elements(a)
    try await a.doc.restore(v1)
    #expect(try elements(a) == [sa, sb, sc])
    try checkInvariants(a.doc, "restore")
    let pinned = await a.doc.versions(of: p).filter { $0.reason == .beforeRestore }
    #expect(pinned.count == 1 && pinned.allSatisfy(\.reason.isPinned))
    if let pin = pinned.first { #expect(try await a.doc.content(of: pin).elements == pre) }

    try a.doc.undo()
    #expect(try elements(a) == pre)
    try checkInvariants(a.doc, "undo restore")
    try a.doc.redo()
    #expect(try elements(a) == [sa, sb, sc])
    try checkInvariants(a.doc, "redo restore")

    // A value change and a draw-order change in one restore (§8.1).
    let target = [sc.coloured(.white), sa, sb]
    try a.doc.restore(p, to: target, paper: .lined)
    #expect(try elements(a) == target && a.doc.notebook.pages[0].paper == .lined)
    try checkInvariants(a.doc, "reorder")
    try a.doc.undo()
    #expect(try elements(a) == [sa, sb, sc])
    try a.doc.redo()

    try await exchange([a, b], through: cloud)
    #expect(try elements(b) == target && b.doc.notebook.pages[0].paper == .lined)
    #expect(try canonicalSnapshot(a.doc) == canonicalSnapshot(b.doc))
    try checkInvariants(b.doc, "replica")

    try a.relaunch(saving: true)
    #expect(try elements(a) == target)
    for v in await a.doc.versions(of: p) { #expect(try await a.doc.content(of: v).missing == 0) }
}

@Test @MainActor func aPageTrashedBySyncCanBeListedPreviewedAndRestored() async throws {
    let (a, b) = try pair(bAhead: 3_600_000)   // B's trash outstamps A's ink
    let cloud = FakeCloud()
    let p = a.doc.notebook.pages[0].id
    try await a.send(to: cloud)
    try await b.fetch(from: cloud)

    let strokes = [inkStroke(1), inkStroke(2)]
    try a.doc.apply(.add(strokes), to: p)   // not sent yet
    try b.doc.removePage(p)
    try await b.send(to: cloud)
    try await a.send(to: cloud)
    try await a.fetch(from: cloud)

    func holds(_ r: SimReplica) throws -> Bool { try Set(r.doc.content(for: p).elements.map(\.id)).isSuperset(of: strokes.map(\.id)) }
    #expect(!a.doc.notebook.pages.contains { $0.id == p })
    #expect(a.trashNotices.contains(p))
    let trashed = try #require(a.doc.trashedPages.first { $0.id == p })
    #expect(trashed.trashedAt != nil)
    let preview = try await a.doc.loadContent(for: p, includingTrashed: true)
    #expect(Set(preview.elements.map(\.id)).isSuperset(of: strokes.map(\.id)))
    await #expect(throws: StorageError.pageNotFound(p)) { try await a.doc.loadContent(for: p) }

    try a.doc.restoreTrashedPage(p)
    #expect(a.doc.notebook.pages.contains { $0.id == p })
    #expect(try holds(a))
    try checkInvariants(a.doc, "restored")
    try await a.send(to: cloud)
    try await b.fetch(from: cloud)
    #expect(b.doc.notebook.pages.contains { $0.id == p })
    #expect(try holds(b))
    try checkInvariants(b.doc, "B")

    try a.doc.undo()
    #expect(!a.doc.notebook.pages.contains { $0.id == p })
    try checkInvariants(a.doc, "undo")
}

@Test @MainActor func restoringABeforeSyncVersionBringsATrashedPageBackInOneStep() async throws {
    let (a, b) = try pair(bAhead: 3_600_000)
    let clock = FakeClock(), cloud = FakeCloud()
    a.doc.now = { clock.now }
    let p = a.doc.notebook.pages[0].id
    try await a.send(to: cloud)
    try await b.fetch(from: cloud)

    let mine = [inkStroke(1), inkStroke(2)], theirs = inkStroke(3)
    try a.doc.apply(.add(mine), to: p)
    try b.doc.apply(.add([theirs]), to: p)
    try b.doc.removePage(p)
    try await b.send(to: cloud)
    clock.advance(120)
    try await a.send(to: cloud)
    try await a.fetch(from: cloud)
    #expect(!a.doc.notebook.pages.contains { $0.id == p } && a.trashNotices.contains(p))

    let v = try #require(await a.doc.versions(of: p).first { $0.reason == .beforeSync })
    #expect(try await a.doc.content(of: v).elements == mine)
    try await a.doc.restore(v)
    #expect(a.doc.notebook.pages.contains { $0.id == p })
    #expect(try a.doc.content(for: p).elements == mine)
    try checkInvariants(a.doc, "restore")
    try a.doc.undo()   // one step: the page goes back to the trash and their stroke comes back
    #expect(!a.doc.notebook.pages.contains { $0.id == p })
    #expect(try Set(a.doc.content(for: p).elements.map(\.id)) == Set((mine + [theirs]).map(\.id)))
    try checkInvariants(a.doc, "undo")
}

// MARK: Crash safety

@Test @MainActor func aCrashAtEveryWriteStepLeavesEveryVersionReadable() async throws {
    struct Crash: Error {}
    for step in [WriteStep.afterPack, .afterBeforeRecords, .afterPageFiles, .afterNotebook, .afterAfterRecords] {
        var f = try Fixture()
        let p = f.page
        let (sa, sb, sc) = (inkStroke(0), inkStroke(10), inkStroke(20))
        try f.save(.add([sa, sb, sc]))
        f.clock.advance(120)
        try f.doc.apply(.update([sb.moved(by: 4)]), to: p)
        try f.doc.apply(.add([inkStroke(50)]), to: p)
        let v = try await f.version(.pause)
        try f.doc.apply(.update([sc.moved(by: 6)]), to: p)   // newer work, unsaved
        let pre = try f.doc.content(for: p).elements
        try await f.doc.restore(v)
        f.doc.writer.fault = { if $0 == step { throw Crash() } }
        #expect(throws: Crash.self) { try f.doc.save() }

        try f.relaunch()
        let versions = await f.doc.versions(of: p)
        for v in versions { #expect(try await f.doc.content(of: v).missing == 0, "\(step) \(v.reason)") }
        if try f.doc.content(for: p).elements == [sa, sb, sc] {
            let pin = versions.first { $0.reason == .beforeRestore }
            #expect(pin != nil, "\(step): the restored file is on disk, so the state it replaced must be too")
            if let pin { #expect(try await f.doc.content(of: pin).elements == pre, "\(step)") }
        }
        try f.save(.add([inkStroke(60)]))
        #expect(f.doc.lastHistoryError == nil)
    }
}

@Test @MainActor func corruptOrMissingHistoryNeverBlocksOpeningOrSaving() async throws {
    var f = try Fixture()
    let p = f.page
    let (sa, sb, sc) = (inkStroke(0), inkStroke(10), inkStroke(20))
    try f.save(.add([sa, sb, sc]))
    try f.relaunch()
    try f.save(.add([inkStroke(30)]))   // .baseline [A, B, C]: its chunk goes in the first pack
    f.clock.advance(120)
    try f.save(.update([sc.moved(by: 5)]))   // C's old value leaves the file: second pack

    // A lost pack: the version is partial. In-place restore refuses; a copy takes what resolves.
    let packs = try f.packs()
    #expect(packs.count == 2)
    try FileManager.default.removeItem(at: f.historyDir.appending(path: packs.last!))
    try f.relaunch()
    let v = try #require(await f.doc.versions(of: p).first { $0.reason == .baseline && $0.elementCount == 3 })
    let partial = try await f.doc.content(of: v)
    #expect(partial.missing == 1 && partial.elements == [sa, sb])
    await #expect(throws: HistoryError.incompleteVersion(missing: 1)) { try await f.doc.restore(v) }
    let copy = try await f.doc.restoreAsCopy(v)
    #expect(try f.doc.content(for: copy.id).elements.count == 2)
    #expect(f.doc.notebook.pages.map(\.id) == [p, copy.id])

    // Garbage versions.json: quarantined, and the page still opens and saves, with fresh history.
    try Data("not json".utf8).write(to: f.versionsFile)
    try f.relaunch()
    #expect(await f.doc.versions(of: p).isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.historyDir.path).contains { $0.hasPrefix("versions.corrupt-") })
    try f.save(.add([inkStroke(40)]))
    #expect(await f.doc.versions(of: p).count == 1)
    #expect(try f.doc.content(for: p).elements.count == 5)
}

// MARK: Retention

private let utc: Calendar = {
    var c = Calendar(identifier: .iso8601)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

private func record(_ at: Date, _ reason: VersionReason = .pause) -> VersionRecord {
    VersionRecord(id: UUID(), at: at, reason: reason, elementCount: 0, paper: .blank, chunks: Data())
}

@Test func retentionThinsByCalendarBucketsAndKeepsPinsAndTheTrashAnchor() {
    let now = utc.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 13, minute: 37))!
    var rs = stride(from: 60 * 86_400.0, through: 0, by: -1_200).map { record(now - $0) }
    let pin = record(now - 20 * 86_400 - 77, .beforeRestore)
    let trashedAt = now - 45 * 86_400 - 500
    rs.append(pin)
    var policy = RetentionPolicy()
    let roomy = policy.keep(rs, now: now, cal: utc, trashedAt: trashedAt, liveBytes: { _ in 0 }, pageFileBytes: 0)

    let anchor = rs.filter { $0.at <= trashedAt }.max { $0.at < $1.at }!
    // In each bucket: the newest is kept, and nothing else unless protected (the pin, the trash anchor).
    func check(_ ages: Range<TimeInterval>, _ unit: Calendar.Component) {
        let inRange = rs.filter { ages.contains(now.timeIntervalSince($0.at)) }
        let buckets = Dictionary(grouping: inRange) { utc.dateInterval(of: unit, for: $0.at)!.start }
        for (start, group) in buckets {
            let newest = group.filter { $0.id != pin.id }.max { $0.at < $1.at }!
            let extra = group.filter { roomy.contains($0.id) && $0.id != newest.id }
            #expect(roomy.contains(newest.id) && extra.allSatisfy { [pin.id, anchor.id].contains($0.id) }, "\(unit) \(start)")
        }
    }
    #expect(rs.filter { now.timeIntervalSince($0.at) < 3_600 }.allSatisfy { roomy.contains($0.id) })
    check(3_600..<86_400, .hour)
    check(86_400..<30 * 86_400, .day)
    check(30 * 86_400..<61 * 86_400, .weekOfYear)
    #expect(roomy.contains(rs.max { $0.at < $1.at }!.id))
    #expect(roomy.contains(anchor.id) && roomy.contains(pin.id))
    let again = policy.keep(rs.filter { roomy.contains($0.id) }, now: now, cal: utc, trashedAt: trashedAt, liveBytes: { _ in 0 }, pageFileBytes: 0)
    #expect(again == roomy, "keep is idempotent")

    // A tiny budget thins everything that isn't protected; pins, the newest and the trash anchor survive.
    policy.budget = (0, 0)
    let tight = policy.keep(rs, now: now, cal: utc, trashedAt: trashedAt, liveBytes: { $0.count * 1_000_000 }, pageFileBytes: 0)
    #expect(tight == [pin.id, anchor.id, rs.max { $0.at < $1.at }!.id])
}

@Test @MainActor func fortyDaysOfEditsKeepTheVersionFromAWeekAgo() async throws {
    let start = utc.date(from: DateComponents(year: 2026, month: 3, day: 1))!
    let f = try Fixture(clock: FakeClock(start))
    let p = f.page
    var endOfDay: [[UUID]] = []
    for day in 0..<40 {
        f.clock.now = start + Double(day) * 86_400 + 9 * 3_600
        for session in 0..<3 {
            let elements = try f.doc.content(for: p).elements
            try f.doc.apply(.add([inkStroke(Float(day * 10 + session), points: 20)]), to: p)
            if let first = elements.first { try f.doc.apply(.update([first.moved(by: 1)]), to: p) }
            try f.doc.save()
            f.clock.advance(2 * 3_600)
        }
        try f.store.saveAll()   // checkpoint: .close at the end of the day
        endOfDay.append(try f.doc.content(for: p).elements.map(\.id))
    }
    let before = f.historyBytes()
    let now = start + 39 * 86_400 + 20 * 3_600
    await f.doc.compactHistory(now: now, calendar: utc)
    let after = f.historyBytes()
    let week = try #require(await f.doc.version(of: p, asOf: now - 7 * 86_400))
    let content = try await f.doc.content(of: week)
    #expect(content.missing == 0 && content.elements.map(\.id) == endOfDay[32])
    let kept = await f.doc.versions(of: p)
    for v in kept { #expect(try await f.doc.content(of: v).missing == 0) }
    print("[history] 40 days: \(kept.count) versions kept, history \(before / 1024) KiB -> \(after / 1024) KiB after GC")
    #expect(after < before)
}

/// A 100-point stroke with hand-like jitter (a seeded LCG), so neither the page file nor the packs compress unrealistically well.
private func scribble(_ seed: Int) -> CanvasElement {
    var r = UInt64(truncatingIfNeeded: seed) &* 6_364_136_223_846_793_005 &+ 1
    func jitter() -> Float { r = r &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Float(r >> 40) / Float(1 << 24) - 0.5 }
    var x = Float(seed % 40) * 15, y = Float(seed / 40 % 60) * 12
    return .stroke(Stroke(tool: .pen, color: .black, width: 2, points: (0..<100).map { i in
        x += 0.8 + jitter(); y += jitter() * 2
        return StrokePoint(x: x, y: y, pressure: 0.5 + jitter() * 0.3, timeOffset: Float(i) * 0.008)
    }))
}

/// §13.6: a 1,000-stroke page edited for 30 days with default retention stays under 20% history overhead.
@Test @MainActor func thirtyDaysOfEditsKeepHistoryUnderAFifthOfThePage() async throws {
    let start = utc.date(from: DateComponents(year: 2026, month: 4, day: 1, hour: 8))!
    var f = try Fixture(clock: FakeClock(start))
    let p = f.page
    var seed = 0
    func next() -> CanvasElement { seed += 1; return scribble(seed) }
    try f.save(.add((0..<1_000).map { _ in next() }))
    var peak = 0.0
    for day in 0..<30 {
        if day > 0 { try f.relaunch() }
        f.clock.now = start + Double(day) * 86_400
        var ops: [() throws -> Void] = (0..<12).map { _ in { try f.doc.apply(.add([next()]), to: p) } }
        ops += (0..<3).map { _ in { try f.doc.apply(.remove([f.doc.content(for: p).elements.randomElement()!.id]), to: p) } }
        ops.append {   // lasso move of 4 adjacent strokes
            let e = try f.doc.content(for: p).elements, i = Int.random(in: 0..<(e.count - 4))
            try f.doc.apply(.update(e[i..<i + 4].map { $0.moved(by: 5) }), to: p)
        }
        ops.append {
            let e = try f.doc.content(for: p).elements.shuffled().prefix(2)
            try f.doc.apply(.update(e.map { $0.coloured(ColorRGBA(r: 200, g: 0, b: 0)) }), to: p)
        }
        for session in 0..<6 {
            for (i, op) in ops.enumerated() where i % 6 == session {
                try op()
                f.clock.advance(30)
            }
            f.doc.checkpoint()
            try await f.doc.saveInBackground()   // routine: GC runs once a day
            let h = Double(f.historyBytes())
            peak = max(peak, h / (Double(f.packageBytes()) - h))
            f.clock.advance(2 * 3_600)
        }
    }
    await f.doc.compactHistory(now: f.clock.now, calendar: .current)
    let history = Double(f.historyBytes()), page = Double(f.packageBytes()) - history
    let kept = await f.doc.versions(of: p)
    for v in kept { #expect(try await f.doc.content(of: v).missing == 0) }
    print("[storage] 1k strokes x 100 points, 30 days: \(kept.count) versions, history \(Int(history) / 1024) KiB, "
          + "rest of package \(Int(page) / 1024) KiB, ratio \(history / page) after GC, peak \(peak)")
    #expect(history / page < 0.20)
}

/// A post-image whose values aren't all in the file being written (a newer edit landed first) is stored as a
/// "before" record, and the values only it holds are packed: here a stroke value that is in neither the old nor the
/// new file (an erase would not do: the tombstone keeps the value in the file).
@Test @MainActor func aStaleCloseCaptureStillReadsBackWhole() async throws {
    let f = try Fixture()
    let p = f.page
    try f.save(.add([inkStroke(0)]))
    let y = inkStroke(50, points: 20)
    try f.doc.apply(.add([y]), to: p)
    f.doc.checkpoint()                               // .close holds y
    try f.save(.update([y.moved(by: 9)]))   // y's first value never reaches a page file
    let close = try await f.version(.close)
    let content = try await f.doc.content(of: close)
    #expect(content.missing == 0 && content.elements.last.map { ElementBlob.ref($0) } == ElementBlob.ref(y))
}

// MARK: Race

@Test @MainActor func aBackgroundSaveRacingASynchronousSaveWritesEachCaptureOnce() async throws {
    let f = try Fixture()
    let p = f.page
    try f.doc.apply(.add((0..<300).map { inkStroke(Float($0), points: 50) }), to: p)   // .baseline
    let doc = f.doc
    let background = Task { try await doc.saveInBackground() }
    await Task.yield()   // its snapshot holds the .baseline capture
    f.clock.advance(120)
    try f.save(.add([inkStroke(999)]))   // .pause
    try await background.value
    #expect(f.doc.captureQueue.isEmpty)
    struct File: Decodable { struct R: Decodable { var id: UUID }; var versions: [R] }
    let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: f.versionsFile))
    #expect(file.versions.count == 2 && Set(file.versions.map(\.id)).count == 2)
    #expect(await f.doc.versions(of: p).map(\.reason) == [.pause, .baseline])
}

// MARK: Review fixes

/// The raw `gcAt` of the first page's versions.json.
@MainActor private func gcAt(_ f: Fixture) throws -> String { "\(try readJSON(f.versionsFile)["gcAt"]!)" }

/// Three strokes and one version on disk: the empty page's `.baseline`.
@MainActor private func pageWithAVersion(_ f: inout Fixture) async throws -> PageVersion {
    try f.save(.add([inkStroke(0), inkStroke(10), inkStroke(20)]))
    let versions = await f.doc.versions(of: f.page)
    try #require(versions.count == 1)
    return versions[0]
}

@Test @MainActor func packPileUpDoesNotRunGCOnEverySave() async throws {
    let f = try Fixture()
    try await f.autosave(.add((0..<200).map { inkStroke(Float($0), points: 10) }))
    var last = try gcAt(f), runs = 0
    for _ in 0..<60 {   // all inside the keep-all hour: GC can't drop these packs
        let e = try f.doc.content(for: f.page).elements
        try f.doc.apply(.remove([e[0].id]), to: f.page)
        f.clock.advance(70)
        try await f.doc.saveInBackground()
        if try gcAt(f) != last { runs += 1; last = try gcAt(f) }
    }
    let packs = try f.packs().count
    #expect(packs > 32 && runs <= packs / 16 + 1, "\(runs) GC runs for \(packs) packs")
}

@Test @MainActor func restoreRefusesWhenHistoryIsReadOnly() async throws {
    var f = try Fixture()
    let v = try await pageWithAVersion(&f)
    var json = try readJSON(f.versionsFile)
    json["format"] = HistoryFormat.versionsFormat + 1
    try writeJSON(json, to: f.versionsFile)
    try f.relaunch()
    #expect(await f.doc.versions(of: f.page).map(\.id) == [v.id], "listed if readable")
    let before = try f.doc.content(for: f.page).elements
    await #expect(throws: HistoryError.historyUnavailable) { try await f.doc.restore(v) }
    #expect(try f.doc.content(for: f.page).elements == before)
    #expect(try await f.doc.restoreAsCopy(v).id != f.page, "a copy still works")
}

@Test @MainActor func restoreRefusesAfterAHistoryWriteFails() async throws {
    var f = try Fixture()
    let v = try await pageWithAVersion(&f)
    try f.lockHistory(true)
    defer { try? f.lockHistory(false) }
    f.clock.advance(120)
    try f.save(.add([inkStroke(30)]))   // .pause: its pack can't be written
    #expect(f.doc.lastHistoryError != nil)
    let before = try f.doc.content(for: f.page).elements
    await #expect(throws: HistoryError.historyUnavailable) { try await f.doc.restore(v) }
    #expect(try f.doc.content(for: f.page).elements == before)
}

/// A version holding three strokes. Sync is off, so an erase really takes ink out of the page file (with sync on
/// it stays in `sync.removed` until tombstone GC).
@MainActor private func versionWithInk(_ f: inout Fixture, _ ink: [CanvasElement]) async throws -> PageVersion {
    f.doc.tracker = nil
    try f.save(.add(ink))
    f.clock.advance(120)
    try f.save(.add([inkStroke(30)]))   // .pause: the page with `ink`
    return try await f.version(.pause)
}

@Test @MainActor func historyIsRetriedAfterAWriteFails() async throws {
    var f = try Fixture()
    let ink = [inkStroke(0), inkStroke(10), inkStroke(20)]
    let v = try await versionWithInk(&f, ink)
    try f.lockHistory(true)
    defer { try? f.lockHistory(false) }
    f.clock.advance(120)
    try f.save(.add([inkStroke(40)]))   // nothing leaves the file, so the edit is saved
    #expect(f.doc.lastHistoryError != nil)

    try f.lockHistory(false)
    try f.save(.remove(ink.map(\.id)))
    #expect(f.doc.lastHistoryError == nil)
    #expect(try await f.isWhole(v, ink))
}

@Test @MainActor func inkStaysInThePageFileUntilHistoryHasPackedIt() async throws {
    var f = try Fixture()
    let ink = [inkStroke(0), inkStroke(10), inkStroke(20)]
    let v = try await versionWithInk(&f, ink)
    try f.lockHistory(true)
    defer { try? f.lockHistory(false) }
    var reported: String?
    f.doc.onHistoryError = { reported = $0 }
    try f.doc.apply(.remove(ink.map(\.id)), to: f.page)
    #expect(throws: (any Error).self) { try f.doc.save() }
    #expect(reported != nil)
    #expect(try f.inkOnDisk().count == 4)

    try f.lockHistory(false)
    try f.doc.save()
    #expect(try f.inkOnDisk().count == 1)
    #expect(try await f.doc.content(of: v).missing == 0)
}

/// A saved version whose ink only the page file holds, reopened cold: listing its refs has to read the pack.
@MainActor private func coldVersionWithInk(_ f: inout Fixture, _ ink: [CanvasElement]) async throws -> PageVersion {
    let v = try await versionWithInk(&f, ink)
    try f.relaunch()
    f.doc.tracker = nil
    // The session's first change queues a baseline capture. Saved on its own, so the next save captures nothing.
    try f.save(.add([inkStroke(40)]))
    f.doc.writer.forget([f.page])   // drops the warm history state, as trimming the cache does
    return v
}

/// Fails the first `times` reads of every pack, or only of the pack called `name`, and counts the reads.
private final class ReadFault: @unchecked Sendable {
    var times: Int
    var reads: [String: Int] = [:]
    private let name: String?

    init(_ times: Int, of name: String? = nil) {
        self.times = times
        self.name = name
    }

    func hit(_ pack: String) throws {
        guard name == nil || name == pack else { return }
        reads[pack, default: 0] += 1
        if reads[pack]! <= times { throw CocoaError(.fileReadUnknown) }
    }
}

@Test @MainActor func aPackReadThatFailsOnceStillKeepsTheVersionsInk() async throws {
    var f = try Fixture()
    let ink = [inkStroke(0), inkStroke(10), inkStroke(20)]
    let v = try await coldVersionWithInk(&f, ink)
    let fault = ReadFault(1)
    f.doc.writer.historyReadFault = { try fault.hit($0) }
    try f.save(.remove(ink.map(\.id)))
    #expect(!fault.reads.isEmpty, "the save did read the packs")
    try f.relaunch()
    #expect(try await f.isWhole(v, ink))
}

@Test @MainActor func aPackThatStaysUnreadableHoldsTheSaveUntilItCanBeRead() async throws {
    var f = try Fixture()
    let ink = [inkStroke(0), inkStroke(10), inkStroke(20)]
    let v = try await coldVersionWithInk(&f, ink)
    let fault = ReadFault(.max)
    f.doc.writer.historyReadFault = { try fault.hit($0) }
    try f.doc.apply(.remove(ink.map(\.id)), to: f.page)
    #expect(throws: (any Error).self) { try f.doc.save() }
    #expect(try f.inkOnDisk().count == 5, "nothing left the page file")
    #expect(f.doc.hasUnsavedChanges)

    fault.times = 0
    try f.doc.save()
    #expect(try f.inkOnDisk().count == 2)
    #expect(try await f.isWhole(v, ink))
}

/// What the refs of `historyWithTwoChunks` stand for, in order.
private let twoChunkValues = [Data([1, 2, 3]), Data([4, 5, 6]), Data([7, 8, 9])]

/// Damages a pack's contents, or the whole file. Its header stays valid unless `header`, so the pack is still indexed.
/// Returns the good bytes.
@discardableResult private func damage(_ url: URL, header: Bool = false) throws -> Data {
    let good = try Data(contentsOf: url)
    var bad = good
    for i in header ? 0..<good.count : try Pack.toc(good).body { bad[bad.startIndex + i] = 0xFF }
    try bad.write(to: url)
    return good
}

/// One page's history folder, with no document around it.
private struct HistoryFolder {
    let dir = syncRoot().appending(path: "history", directoryHint: .isDirectory).appending(path: "page", directoryHint: .isDirectory)
    let now: Date

    init(now: Date = Date(timeIntervalSince1970: 1_700_000_000)) throws {
        self.now = now
        try FileManager.default.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    /// The history as a new process reads it.
    func open() throws -> PageHistory { try PageHistory(dir: dir, now: now) }
    func file(_ name: String) -> URL { dir.appending(path: name) }
    func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() }
    func packs() throws -> [String] { try names().filter { $0.hasSuffix(".pack") } }
}

extension PageHistory {
    /// A clean-up on a page whose file holds none of the versions' values.
    fileprivate func collect(at now: Date, policy: RetentionPolicy = RetentionPolicy()) throws {
        try collect(now: now, calendar: utc, policy: policy, trashedAt: nil, fileRefs: [], pageFileBytes: 0)
    }
}

/// One record whose two ref chunks sit in two packs, and the pack names in the order they were written.
private func historyWithTwoChunks() throws -> (folder: HistoryFolder, refs: [[Ref]], packs: [String]) {
    let folder = try HistoryFolder(), now = folder.now, h = try folder.open()
    let all = twoChunkValues.map { Ref(of: $0) }, refs = [Array(all[0...1]), [all[2]]]
    var chunkRefs = Data(), packs: [String] = []
    for part in refs {
        let chunk = HistoryFormat.chunks(part)[0], r = Ref(of: chunk)
        chunkRefs.append(contentsOf: r.bytes)
        try h.writePack([(ref: r, kind: 1, data: chunk)], now: now)
        packs.append(try #require(h.packed[r]))
    }
    try h.append([VersionRecord(id: UUID(), at: now, reason: .pause, elementCount: 3, paper: .blank, chunks: chunkRefs)])
    return (folder, refs, packs)
}

/// Damaged for good: what can still be read is protected, and the partial set isn't remembered as the whole one.
@Test func aDamagedChunkDoesNotHideTheRecordsOtherRefs() throws {
    let (folder, refs, packs) = try historyWithTwoChunks()
    let url = folder.file(packs[1]), good = try damage(url)

    let h = try folder.open()
    #expect(try h.loadInUse() == Set(refs[0]))
    #expect(h.inUse == nil)
    h.endOperation()
    try good.write(to: url)   // repaired, for example from a backup
    #expect(try h.loadInUse() == Set(refs.joined()))
    #expect(h.inUse == Set(refs.joined()))
}

/// Many versions share a damaged pack: it is read once per save, and never makes the in-use set look complete.
@Test func aDamagedPackIsReadOncePerSave() throws {
    let (folder, refs, packs) = try historyWithTwoChunks(), now = folder.now
    let writer = try folder.open(), first = writer.records[0]
    try writer.append((0..<20).map { _ in
        VersionRecord(id: UUID(), at: now, reason: .pause, elementCount: 3, paper: .blank, chunks: first.chunks)
    })
    let url = folder.file(packs[1]), good = try damage(url)

    let h = try folder.open()
    var reads: [String: Int] = [:]
    h.readFault = { reads[$0, default: 0] += 1 }
    for save in 1...3 {
        #expect(try h.loadInUse() == Set(refs[0]))
        #expect(try h.loadInUse() == Set(refs[0]), "a second look in the same save")
        #expect(h.inUse == nil, "incomplete, so not remembered as the whole set")
        #expect(reads[packs[1]] == save)
        h.endOperation()
    }
    try good.write(to: url)
    #expect(try h.loadInUse() == Set(refs.joined()))
    #expect(h.inUse == Set(refs.joined()))

    // A disk error is not damage: it is never remembered, so the next try reads again.
    let blip = try folder.open()
    var fail = true
    blip.readFault = { if fail, $0 == packs[1] { throw CocoaError(.fileReadUnknown) } }
    #expect(throws: (any Error).self) { try blip.loadInUse() }
    fail = false
    #expect(try blip.loadInUse() == Set(refs.joined()))
}

/// GC must not sweep ink because the pack that lists it couldn't be read at that moment.
@Test func gcChangesNothingWhileARecordCannotBeRead() throws {
    let (folder, refs, _) = try historyWithTwoChunks(), now = folder.now
    let writer = try folder.open()
    // The version's values left the page file long ago: only this pack holds them.
    try writer.writePack(twoChunkValues.map { (ref: Ref(of: $0), kind: 0, data: $0) }, now: now)
    let before = try folder.names()

    let down = try folder.open(), lasting = ReadFault(.max)
    down.readFault = { try lasting.hit($0) }
    #expect(throws: (any Error).self) { try down.collect(at: now) }
    down.endOperation()
    #expect(try folder.names() == before)

    let blip = try folder.open(), once = ReadFault(1)
    blip.readFault = { try once.hit($0) }
    try blip.collect(at: now)
    blip.endOperation()
    #expect(try folder.names() == before)
    #expect(blip.inUse == Set(refs.joined()))
    once.times = 0
    #expect(refs.joined().allSatisfy { blip.blob($0) != nil })
}

/// THE-90: nobody can say what a damaged version needs, so GC deletes no pack while that version is kept.
/// `header`: damage the table of contents too, so the pack isn't even indexed.
@Test(arguments: [false, true]) func gcDeletesNoPackWhileAKeptVersionIsDamaged(header: Bool) throws {
    let (folder, refs, packs) = try historyWithTwoChunks(), now = folder.now
    let writer = try folder.open()
    // The values left the page file long ago. One pack each, so no other live value keeps a pack alive.
    for v in twoChunkValues { try writer.writePack([(ref: Ref(of: v), kind: 0, data: v)], now: now) }
    let before = try folder.names()

    // The pack that lists the version's second part is damaged.
    let url = folder.file(packs[1]), good = try damage(url, header: header)
    let damaged = try folder.open()
    try damaged.collect(at: now + 60)
    #expect(try folder.names() == before)
    #expect(damaged.gcAt == now + 60, "still counts as collected, so it isn't tried again on every save")

    try good.write(to: url)   // repaired, for example from a backup
    let repaired = try folder.open()
    #expect(try repaired.loadInUse() == Set(refs.joined()))
    #expect(refs.joined().allSatisfy { repaired.blob($0) != nil }, "the version is whole again")

    // Once retention drops the damaged version, clean-up works again: only what the new version needs stays.
    try damage(url, header: header)
    let last = try folder.open()
    let chunk = HistoryFormat.chunks([refs[0][0]])[0], c = Ref(of: chunk), later = now + 3_000 * 86_400
    try last.writePack([(ref: c, kind: 1, data: chunk)], now: later)
    try last.append([VersionRecord(id: UUID(), at: later, reason: .pause, elementCount: 1, paper: .blank, chunks: c.bytes.reduce(into: Data()) { $0.append($1) })])
    var tight = RetentionPolicy()
    tight.budget = (0, 0)
    try last.collect(at: later, policy: tight)
    #expect(last.records.count == 1)
    #expect(last.blob(refs[0][0]) != nil && last.blob(refs[0][1]) == nil && last.blob(refs[1][0]) == nil)
}

/// A pack with a damaged body still lists its refs. New versions must not count on it, and clean-up must recover.
@Test @MainActor func aDamagedPackDoesNotSpoilLaterVersions() async throws {
    var f = try Fixture()
    f.doc.tracker = nil
    try f.save(.add((0..<300).map { inkStroke(Float($0)) }))
    f.clock.advance(120)
    try f.save(.add([inkStroke(400)]))   // .pause: the page's ref list goes in the first pack
    let first = Set(await f.doc.versions(of: f.page).map(\.id))
    #expect(!first.isEmpty)
    for name in try f.packs() { try damage(f.historyDir.appending(path: name)) }

    for day in 1...60 {
        if day % 20 == 1 { try f.relaunch(); f.doc.tracker = nil }
        f.clock.advance(86_400)
        try await f.autosave(.add([inkStroke(Float(400 + day))]))   // routine: runs GC
    }
    try f.relaunch()
    let later = await f.doc.versions(of: f.page).filter { !first.contains($0.id) }
    #expect(later.count > 10)
    for v in later { #expect(try await f.doc.content(of: v).missing == 0) }
    #expect(try f.packs().count < later.count + 10, "clean-up works again")
}

/// The same for ink: a value is stored again when it leaves the page and the pack that holds it is damaged.
@Test @MainActor func inkLeavingThePageIsStoredAgainWhenItsPackIsDamaged() async throws {
    var f = try Fixture()
    let ink = [inkStroke(0), inkStroke(10)]
    let v = try await versionWithInk(&f, ink)
    f.clock.advance(1)   // pack names sort by time
    try f.save(.remove(ink.map(\.id)))   // packs both strokes
    let pack = try #require(f.packs().last)
    #expect(try await f.doc.content(of: v).missing == 0)
    _ = try f.doc.undo()
    try f.doc.save()   // back in the page file
    try damage(f.historyDir.appending(path: pack))
    try f.relaunch()
    f.doc.tracker = nil
    #expect(try await f.doc.content(of: v).missing == 0, "the page file has the ink")
    try f.save(.remove(ink.map(\.id)))
    try f.relaunch()
    #expect(try await f.isWhole(v, ink))
}

/// Two packs hold the same refs and one is damaged, whichever the index picks at launch: the good copy is found, and
/// GC keeps it.
@Test(arguments: [0, 1]) func theGoodCopyOfADamagedPackIsUsedAndKept(damaged: Int) throws {
    let (folder, refs, _) = try historyWithTwoChunks(), now = folder.now, all = refs.joined()
    let values = twoChunkValues.map { (ref: Ref(of: $0), kind: UInt8(0), data: $0) }
    let lists = refs.map { part in let c = HistoryFormat.chunks(part)[0]; return (ref: Ref(of: c), kind: UInt8(1), data: c) }
    for name in try folder.packs() { try FileManager.default.removeItem(at: folder.file(name)) }
    let two = try folder.open()
    try two.writePack(values + lists, now: now)
    let one = Set(two.packs.keys)
    try two.writePack(values + lists, now: now + 1)
    let names = [one.first!, two.packs.keys.first { !one.contains($0) }!]
    try damage(folder.file(names[damaged]))

    let h = try folder.open()
    #expect(try h.loadInUse() == Set(all) && h.inUse != nil)
    try h.collect(at: now + 60)
    #expect(try folder.packs() == [names[1 - damaged]])
    let fresh = try folder.open()
    #expect(all.allSatisfy { fresh.blob($0) != nil })
}

/// GC rewrites a pack that is mostly unused. A damaged pack that also lists its live refs doesn't make the copy needless.
@Test func rewritingAPackDoesNotCountOnADamagedCopy() throws {
    let (folder, refs, _) = try historyWithTwoChunks(), now = folder.now, junk = Data(repeating: 1, count: 10_000)
    let values = twoChunkValues.map { (ref: Ref(of: $0), kind: UInt8(0), data: $0) }
    let h = try folder.open(), lists = Set(h.packs.keys)
    try h.writePack(values, now: now)   // the only pack with the third value, so it stays
    let bad = try #require(h.packs.keys.first { !lists.contains($0) })
    try h.writePack(values.dropLast() + [(ref: Ref(of: junk), kind: 0, data: junk)], now: now + 1)
    try damage(folder.file(bad))
    try h.collect(at: now + 60)
    let fresh = try folder.open()
    #expect(fresh.packed[Ref(of: junk)] == nil, "it was rewritten")
    #expect(refs[0].allSatisfy { fresh.blob($0) != nil })
}

/// Damage can also leave a pack that unpacks to other bytes. A ref is the hash of its bytes, so that shows.
@Test func bytesThatDoNotMatchTheirRefAreNotUsed() throws {
    let (folder, refs, packs) = try historyWithTwoChunks()
    let chunk = HistoryFormat.chunks(refs[1])[0]
    try Pack.encode([(ref: Ref(of: chunk), kind: 1, data: Data(repeating: 9, count: chunk.count))]).write(to: folder.file(packs[1]))
    let h = try folder.open()
    #expect(h.chunkRefs(Ref(of: chunk)) == nil)
    #expect(try h.loadInUse() == Set(refs[0]) && h.inUse == nil, "incomplete, not a wrong list")
}

@Test @MainActor func everyNewlyFailingPageIsReportedOnce() async throws {
    let f = try Fixture()
    let pages = [f.page, try f.doc.addPage().id, try f.doc.addPage().id]
    try f.doc.save()
    var reports: [String] = []
    f.doc.onHistoryError = { reports.append($0) }
    let fm = FileManager.default
    // A file where the page's history folder belongs: loading it fails, and it isn't a decode error.
    func breakHistory(_ p: UUID) throws {
        let dir = NotebookWriter.historyDir(f.doc.packageURL, p)
        try fm.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: dir)
        try Data().write(to: URL(fileURLWithPath: dir.path))
        f.doc.writer.forget([p])
    }
    func draw(_ on: [UUID]) throws {
        f.clock.advance(120)
        for p in on { try f.doc.apply(.add([inkStroke(0)]), to: p) }
        try f.doc.save()
    }
    for p in pages { try breakHistory(p) }

    try draw([pages[0]])
    #expect(reports.count == 1 && reports[0].contains(pages[0].uuidString))
    // The first page is still failing: both new ones are reported, the first isn't repeated.
    try draw([pages[1], pages[2]])
    #expect(reports.count == 3)
    #expect(Set(pages.filter { p in reports.dropFirst().contains { $0.contains(p.uuidString) } }) == [pages[1], pages[2]])
    for _ in 0..<3 { try draw(pages) }
    #expect(reports.count == 3, "a retry that fails the same way stays quiet")

    // One page recovers: the others' error stays, and a new failure on it is news again.
    try fm.removeItem(at: NotebookWriter.historyDir(f.doc.packageURL, pages[2]))
    try draw([pages[2]])
    #expect(reports.count == 3)
    let still = try #require(f.doc.lastHistoryError)
    #expect(!still.contains(pages[2].uuidString))
    try breakHistory(pages[2])
    try draw([pages[2]])
    #expect(reports.count == 4 && reports[3].contains(pages[2].uuidString))

    for p in pages { try fm.removeItem(at: NotebookWriter.historyDir(f.doc.packageURL, p)) }
    try draw(pages)
    #expect(f.doc.lastHistoryError == nil && reports.count == 4)
}

@Test @MainActor func aRetryWhoseMessageChangesIsNotReportedAgain() async throws {
    var f = try Fixture()
    let ink = [inkStroke(0), inkStroke(10), inkStroke(20)]
    _ = try await coldVersionWithInk(&f, ink)
    // A failed pack write names a new file each time; so does this.
    f.doc.writer.historyReadFault = { _ in throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: UUID().uuidString]) }
    var reports = 0
    f.doc.onHistoryError = { _ in reports += 1 }
    try f.doc.apply(.remove(ink.map(\.id)), to: f.page)
    for _ in 0..<3 { #expect(throws: (any Error).self) { try f.doc.save() } }
    #expect(reports == 1)
}

// MARK: Queued history and undo keep the document alive (THE-86)

@Test @MainActor func aDocumentWithOnlyAQueuedVersionStaysAliveUntilItIsWritten() throws {
    let store = try freshStore(), root = store.rootURL
    let id = try store.createNotebook(title: "H", coverColor: .black).id
    let package = Layout.package(root, id)
    func close() throws -> UUID {
        let doc = try store.openNotebook(id), page = doc.notebook.pages[0].id
        try doc.apply(.add([inkStroke(0)]), to: page)
        try doc.save()
        doc.checkpoint()   // queues the `close` version; nothing else is unsaved
        #expect(!doc.hasUnsavedChanges && !doc.captureQueue.isEmpty)
        return page
    }
    let page = try close()
    #expect(store.openDocument(id) != nil, "the queued version would be lost with the document")
    try store.saveAll()
    let records = try PageHistory(dir: NotebookWriter.historyDir(package, page), now: .now).records
    #expect(records.contains { $0.reason == .close && $0.elementCount == 1 })
}

@Test @MainActor func aDocumentWhoseHistoryWriteFailedStaysAliveUntilTheRetry() throws {
    let store = try freshStore(), root = store.rootURL
    let id = try store.createNotebook(title: "H", coverColor: .black).id
    let package = Layout.package(root, id), history = package.appending(path: "history")
    // A file where the history folder belongs: every history write fails, page writes don't.
    try Data().write(to: history)
    func editAndClose() throws -> UUID {
        let doc = try store.openNotebook(id), page = doc.notebook.pages[0].id
        try doc.apply(.add([inkStroke(0)]), to: page)   // queues `baseline`
        try doc.save()
        #expect(!doc.hasUnsavedChanges && doc.lastHistoryError != nil)
        return page
    }
    let page = try editAndClose()
    #expect(store.openDocument(id) != nil)
    try FileManager.default.removeItem(at: history)
    try store.saveAll()
    #expect(try PageHistory(dir: NotebookWriter.historyDir(package, page), now: .now).records.contains { $0.reason == .baseline })
}

@Test @MainActor func aDocumentWhoseUndoIsNotWrittenYetStaysAliveAndIsThenReleased() async throws {
    let store = try freshStore(), root = store.rootURL
    let id = try store.createNotebook(title: "H", coverColor: .black).id
    let package = Layout.package(root, id)
    func editAndClose() throws {
        let doc = try store.openNotebook(id)
        try doc.setTitle("New")
        try doc.save()   // undo.json hasn't been read yet, so this save can't write it
        #expect(!doc.hasUnsavedChanges && doc.canUndo)
        #expect(UndoFile.read(package, notebook: id) == nil)
    }
    try editAndClose()
    #expect(store.openDocument(id) != nil, "this session's undo steps would be lost with the document")
    await store.openDocument(id)?.loadUndo()
    try store.saveAll()
    #expect(UndoFile.read(package, notebook: id)?.undo.count == 1)

    // Nothing is queued any more, so the store lets go. The finished load task may hold it a moment longer.
    for _ in 0..<200 where store.openDocument(id) != nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.openDocument(id) == nil && store.unsavedDocs.isEmpty)
}

@Test @MainActor func reopeningAKeptDocumentStillCountsAsOpeningIt() throws {
    let store = try freshStore()
    let id = try store.createNotebook(title: "H", coverColor: .black).id
    func close() throws {
        let doc = try store.openNotebook(id)
        try doc.apply(.add([inkStroke(0)]), to: doc.notebook.pages[0].id)
        try doc.save()
        doc.checkpoint()
    }
    try close()
    let first = try #require(store.summaries[id]?.lastOpenedAt)
    _ = try store.openNotebook(id, touch: false)
    #expect(store.summaries[id]?.lastOpenedAt == first)
    let again = try store.openNotebook(id)
    let second = try #require(store.summaries[id]?.lastOpenedAt)
    #expect(second > first)
    #expect(!again.hasUnsavedChanges, "opening is not an edit")
    try store.saveAll()
    try again.setTitle("New")
    try again.save()
    #expect(store.summaries[id]?.lastOpenedAt == second, "a later save doesn't bring the old date back")
}

@Test @MainActor func aPurgedDocumentWithQueuedHistoryIsNotKept() throws {
    let store = try freshStore()
    let id = try store.createNotebook(title: "H", coverColor: .black).id
    let doc = try store.openNotebook(id)
    try doc.apply(.add([inkStroke(0)]), to: doc.notebook.pages[0].id)
    try doc.save()
    doc.checkpoint()
    try store.trashNotebook(id)
    doc.checkpoint()
    try store.purgeTrash(before: .distantFuture) { $1 }
    #expect(doc.isDeleted && store.unsavedDocs.isEmpty)
    #expect(throws: (any Error).self) { try doc.apply(.add([inkStroke(1)]), to: doc.notebook.pages[0].id) }
    #expect(store.unsavedDocs.isEmpty)
}

// MARK: Clean-ups within one session

/// Every stored version, read as after a launch: the versions with something missing, and how many there are.
@MainActor private func readAfterRelaunch(_ f: Fixture) async throws -> (incomplete: Int, all: Int) {
    let doc = try freshStore(f.root).openNotebook(f.id, touch: false)
    var incomplete = 0
    let versions = await doc.versions(of: f.page)
    for v in versions where try await doc.content(of: v).missing > 0 { incomplete += 1 }
    return (incomplete, versions.count)
}

/// Erasing step by step goes back through states whose versions, and ref lists, a clean-up of this session dropped.
/// Their lists must be stored again, although the session has read them before.
@Test @MainActor func goingBackToAStateACleanUpDroppedStoresItAgain() async throws {
    let f = try Fixture()
    f.doc.tracker = nil
    try await f.autosave(.add((0..<30).map { inkStroke(Float($0)) }))
    let added = (0..<30).map { inkStroke(Float(100 + $0)) }
    for s in added {   // six minutes apart: an `interval` version each
        f.clock.advance(360)
        try await f.autosave(.add([s]))
    }
    for s in added.reversed() {
        f.clock.advance(360)
        try await f.autosave(.remove([s.id]))
    }
    let read = try await readAfterRelaunch(f)
    #expect(read.all > 10 && read.incomplete == 0)
}

/// Ordinary editing in one session, no damage and no errors. Even seeds run without sync, so ink really leaves the page.
@Test(arguments: 1...8) @MainActor func everyVersionOfARandomSessionIsReadable(seed: Int) async throws {
    let f = try Fixture()
    if seed % 2 == 0 { f.doc.tracker = nil }
    var rng = SplitMix64(seed: UInt64(seed)), versions = 0, cleanUps = Set<Date>()
    for step in 0..<200 {
        f.clock.advance([5, 70, 400, 4_000].randomElement(using: &rng)!)
        switch Int.random(in: 0..<10, using: &rng) {
        case 0...3: try f.doc.apply(.add([inkStroke(Float(step))]), to: f.page)
        case 4:
            if let e = try f.doc.content(for: f.page).elements.randomElement(using: &rng) { try f.doc.apply(.remove([e.id]), to: f.page) }
        case 5...7: if f.doc.canUndo { try f.doc.undo() }
        case 8: if f.doc.canRedo { try f.doc.redo() }
        default: f.doc.checkpoint()
        }
        try await f.doc.saveInBackground()
        if step % 40 == 39 {
            let read = try await readAfterRelaunch(f)
            #expect(read.incomplete == 0, "step \(step)")
            versions = max(versions, read.all)
            cleanUps.insert(try PageHistory(dir: f.historyDir, now: f.clock.now).gcAt)
        }
    }
    #expect(versions > 5 && cleanUps.count > 1, "the run did make versions and clean up")
}

/// The session has read the lists before the pack is damaged. That must not make them count as stored.
@Test @MainActor func aPackDamagedAfterTheSessionReadItIsNotCountedOn() async throws {
    var f = try Fixture()
    f.doc.tracker = nil
    try f.save(.add((0..<300).map { inkStroke(Float($0)) }))
    f.clock.advance(120)
    try f.save(.add([inkStroke(400)]))   // .pause: the page's ref list goes in a pack
    let first = await f.doc.versions(of: f.page)
    #expect(try await f.doc.content(of: first[0]).missing == 0)
    for name in try f.packs() { try damage(f.historyDir.appending(path: name)) }
    f.clock.advance(120)
    try f.save(.add([inkStroke(500)]))   // .pause again: most of the list is the same
    try f.relaunch()
    let later = await f.doc.versions(of: f.page)
    #expect(later.count == first.count + 1)
    #expect(try await f.doc.content(of: later[0]).missing == 0)
}

// MARK: Clean-up and copies, disk errors

/// Three versions, the first two on one day. Each has a pack for its ref list and one for its ink.
private func threeVersions() throws -> (folder: HistoryFolder, h: PageHistory, ids: [UUID], packs: [(list: String, ink: String)]) {
    let day = utc.dateInterval(of: .day, for: Date(timeIntervalSince1970: 1_700_000_000))!.start
    let folder = try HistoryFolder(now: day), h = try folder.open()
    var ids: [UUID] = [], packs: [(list: String, ink: String)] = []
    for (i, v) in twoChunkValues.enumerated() {
        let at = day + Double(i == 2 ? 5 * 86_400 : 3_600 * (i + 1)), r = Ref(of: v), chunk = HistoryFormat.chunks([r])[0], c = Ref(of: chunk)
        try h.writePack([(ref: c, kind: 1, data: chunk)], now: at)
        try h.writePack([(ref: r, kind: 0, data: v)], now: at)
        packs.append((try #require(h.packed[c]), try #require(h.packed[r])))
        ids.append(UUID())
        try h.append([VersionRecord(id: ids[i], at: at, reason: .pause, elementCount: 1, paper: .blank, chunks: Data(c.bytes))])
    }
    h.endOperation()
    return (folder, h, ids, packs)
}

/// A pack that can't be read right now is not a damaged one: its version must not lose its slot to an older one.
@Test func aReadErrorNeverCountsAsDamageInAGC() throws {
    let (folder, h, ids, packs) = try threeVersions(), later = folder.now + 5 * 86_400 + 60
    let before = try folder.names()
    h.readFault = { if $0 == packs[1].ink { throw CocoaError(.fileReadUnknown) } }
    #expect(throws: (any Error).self) { try h.collect(at: later) }
    #expect(try folder.names() == before)
    #expect(try folder.open().records.map(\.id) == ids)
    h.readFault = nil
    h.endOperation()
    try h.collect(at: later)
    #expect(h.records.map(\.id) == [ids[1], ids[2]])
}

/// The index points at a pack that unpacks, but to other bytes; the good copy is in an older pack. GC has to choose
/// the good one before it deletes anything, and delete nothing if that one can't be read now.
@Test(arguments: [false, true]) func gcChoosesTheGoodCopyBeforeItDeletes(readError: Bool) throws {
    let (folder, h, _, packs) = try threeVersions(), later = folder.now + 5 * 86_400 + 60
    let value = twoChunkValues[2], r = Ref(of: value), good = packs[2].ink
    try h.writePack([(ref: r, kind: 0, data: value)], now: later - 59)
    let bad = try #require(h.packed[r])
    #expect(bad != good)
    try Pack.encode([(ref: r, kind: 0, data: Data(repeating: 9, count: value.count))]).write(to: folder.file(bad))
    if readError { h.readFault = { if $0 == good { throw CocoaError(.fileReadUnknown) } } }
    if readError { #expect(throws: (any Error).self) { try h.collect(at: later) } } else { try h.collect(at: later) }
    #expect(FileManager.default.fileExists(atPath: folder.file(good).path))
    #expect(try folder.open().blob(r) == value)
    #expect(FileManager.default.fileExists(atPath: folder.file(bad).path) == readError)
}

/// A clean-up reads every pack that holds needed ink. While one can't be read, that must not happen at every autosave.
@Test @MainActor func aCleanUpThatFailedWaitsAnHour() async throws {
    var f = try Fixture()
    let ink = [inkStroke(0), inkStroke(10)]
    _ = try await versionWithInk(&f, ink)
    f.clock.advance(1)
    try f.save(.remove(ink.map(\.id)))   // a pack with only ink
    let bad = try #require(f.packs().last)
    try f.relaunch()
    f.doc.tracker = nil
    let fault = ReadFault(.max, of: bad)
    f.doc.writer.historyReadFault = { try fault.hit($0) }
    f.clock.advance(90_000)
    func readsInAnAutosave() async throws -> Int {
        fault.reads = [:]
        try await f.autosave(.add([inkStroke(50)]))
        return fault.reads[bad] ?? 0
    }
    func lastCleanUp() throws -> Date { try PageHistory(dir: f.historyDir, now: f.clock.now).gcAt }
    let before = try lastCleanUp()
    #expect(try await readsInAnAutosave() > 0)
    for _ in 0..<3 { f.clock.advance(5); #expect(try await readsInAnAutosave() == 0) }
    f.clock.advance(3_600)
    #expect(try await readsInAnAutosave() > 0, "tried again")
    #expect(try lastCleanUp() == before)
    fault.times = 0
    f.clock.advance(3_601)
    _ = try await readsInAnAutosave()
    #expect(try lastCleanUp() == f.clock.now)
}

/// One slot (hour, day, week) keeps its newest readable version. A damaged one stays only where there is no other.
@Test func aDamagedVersionNeverTakesAReadableOnesPlace() {
    let now = Date(timeIntervalSince1970: 1_800_000_000), day = utc.dateInterval(of: .day, for: now - 5 * 86_400)!.start
    let hour = utc.dateInterval(of: .hour, for: now - 5 * 3_600)!.start, week = utc.dateInterval(of: .weekOfYear, for: now - 60 * 86_400)!.start
    for start in [hour, day, week] {
        let older = record(start + 60), readable = record(start + 120), damaged = record(start + 180), damagedToo = record(start + 240)
        let newest = record(now - 60)
        func keep(_ rs: [VersionRecord]) -> Set<UUID> {
            RetentionPolicy().keep(rs + [newest], now: now, cal: utc, trashedAt: nil, damaged: [damaged.id, damagedToo.id],
                                   liveBytes: { _ in 0 }, pageFileBytes: 0)
        }
        #expect(keep([older, readable, damaged, damagedToo]) == [readable.id, newest.id])
        #expect(keep([damaged, damagedToo]) == [damagedToo.id, newest.id], "alone, a partial version is better than none")
    }
}

/// The two versions that are always kept: the newest, and the last one from before the page was trashed.
@Test func aDamagedVersionDoesNotTakeAProtectedPlace() {
    let now = Date(timeIntervalSince1970: 1_800_000_000), trashedAt = now - 40 * 86_400
    let anchor = record(trashedAt - 9 * 86_400), damagedAnchor = record(trashedAt - 60)
    let newest = record(now - 9 * 86_400), damagedNewest = record(now - 7_200)
    var policy = RetentionPolicy()
    policy.budget = (0, 0)   // drops everything that isn't protected
    let keep = policy.keep([anchor, damagedAnchor, newest, damagedNewest], now: now, cal: utc, trashedAt: trashedAt,
                           damaged: [damagedAnchor.id, damagedNewest.id], liveBytes: { $0.count }, pageFileBytes: 0)
    #expect(keep.isSuperset(of: [anchor.id, newest.id]))
}

enum HistoryDamage: CaseIterable { case list, ink, inkBytes }

/// GC tells the policy which versions are damaged: a ref list that can't be read, ink that is nowhere any more, or ink
/// whose pack still unpacks but holds other bytes than were stored.
@Test(arguments: HistoryDamage.allCases) func gcKeepsTheReadableVersionOfASlot(kind: HistoryDamage) throws {
    let (folder, _, ids, packs) = try threeVersions()
    switch kind {
    case .list: try damage(folder.file(packs[1].list))
    case .ink: try damage(folder.file(packs[1].ink))
    case .inkBytes:
        try Pack.encode([(ref: Ref(of: twoChunkValues[1]), kind: 0, data: Data([0, 0, 0]))]).write(to: folder.file(packs[1].ink))
    }
    let fresh = try folder.open()
    try fresh.collect(at: folder.now + 5 * 86_400 + 60)
    #expect(fresh.records.map(\.id) == [ids[0], ids[2]])
    #expect(fresh.packs.count == 4, "the damaged version's packs went with it")
    #expect([0, 2].allSatisfy { fresh.blob(Ref(of: twoChunkValues[$0])) != nil })
}

@Test func aClockThatRanAheadDoesNotTakeTheNewestVersionsProtection() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let older = record(now - 3 * 3_600), ahead = record(now + 400 * 86_400), latest = record(now - 2 * 3_600)
    var policy = RetentionPolicy()
    policy.budget = (0, 0)
    let keep = policy.keep([older, ahead, latest], now: now, cal: utc, trashedAt: nil,
                           liveBytes: { $0.count * 1_000_000 }, pageFileBytes: 0)
    #expect(keep == [latest.id])
}

@Test @MainActor func aGCDateInTheFutureRunsGCAndResetsIt() async throws {
    let f = try Fixture()
    try await f.autosave(.add([inkStroke(0)]))
    f.clock.advance(400 * 86_400)
    try await f.autosave(.add([inkStroke(10)]))   // over a day since the last GC: gcAt moves 400 days ahead
    let ahead = try gcAt(f)
    f.clock.advance(-400 * 86_400 + 120)   // the clock is corrected
    try await f.autosave(.add([inkStroke(20)]))
    #expect(try gcAt(f) != ahead)
}

@Test @MainActor func damagedRecordFieldsNeverCrashSavingOrReading() async throws {
    var f = try Fixture()
    let v = try await pageWithAVersion(&f)
    var json = try readJSON(f.versionsFile)
    var records = json["versions"] as! [[String: Any]]
    records[0]["chunks"] = Data(count: 17).base64EncodedString()   // not a whole number of refs
    records[0]["elementCount"] = Int.max
    json["versions"] = records
    try writeJSON(json, to: f.versionsFile)
    try f.relaunch()
    #expect(await f.doc.versions(of: f.page).count == 1)
    #expect(try await f.doc.content(of: v).missing > 0)
    f.clock.advance(120)
    let e = try f.doc.content(for: f.page).elements
    try f.save(.update([e[0].moved(by: 4)]))   // a value leaves the file: loads in-use refs
    await f.doc.compactHistory(now: f.clock.now, calendar: utc)
    #expect(try f.doc.content(for: f.page).elements.count == 3)
}

// MARK: Links in page history (ADR-019)

@Test @MainActor func restoreBringsBackLinksAndThePinHoldsTheReplacedOnes() async throws {
    let f = try Fixture()
    let target = LinkTarget(notebookID: f.id, pageID: nil, rect: nil)
    let old = PageLink(rect: CGRect(x: 1, y: 1, width: 10, height: 10), target: target)
    let new = PageLink(rect: CGRect(x: 50, y: 50, width: 10, height: 10), target: target)
    try f.doc.setLinks([old], forPage: f.page)
    try f.save(.add([inkStroke(0)]))   // baseline: the empty page, with `old`
    let v = try #require(await f.doc.versions(of: f.page).first)
    #expect(try await f.doc.content(of: v).links == [old])

    try f.doc.setLinks([new], forPage: f.page)
    try await f.doc.restore(v)
    #expect(f.doc.notebook.pages[0].links == [old])
    #expect(try f.doc.content(for: f.page).elements.isEmpty)
    let pin = try await f.version(.beforeRestore)
    #expect(try await f.doc.content(of: pin).links == [new], "the pin holds the links it replaced")
    try f.doc.undo()
    #expect(f.doc.notebook.pages[0].links == [new], "one undo step")

    let copy = try await f.doc.restoreAsCopy(v)
    #expect(copy.links.count == 1 && copy.links[0].id != old.id && copy.links[0].rect == old.rect)
}

@Test @MainActor func aVersionFromBeforeLinksLeavesLinksAlone() async throws {
    var f = try Fixture()
    let v = try await pageWithAVersion(&f)
    // Strip the key, as an older build wrote it.
    var json = try readJSON(f.versionsFile)
    json["versions"] = (json["versions"] as! [[String: Any]]).map { var r = $0; r["links"] = nil; return r }
    try writeJSON(json, to: f.versionsFile)
    try f.relaunch()
    #expect(try await f.doc.content(of: v).links == nil)
    #expect(try readJSON(f.versionsFile)["format"] as? Int == 1, "an additive key: still format 1")
    let link = PageLink(rect: CGRect(x: 1, y: 1, width: 10, height: 10), target: LinkTarget(notebookID: f.id, pageID: nil, rect: nil))
    try f.doc.setLinks([link], forPage: f.page)
    try await f.doc.restore(v)
    #expect(f.doc.notebook.pages[0].links == [link])
    #expect(try f.doc.content(for: f.page).elements.isEmpty)
}

// MARK: Deleted notebooks (ADR-018)

/// "Restore from history" for a deleted notebook needs no new browser: Recently Deleted keeps the whole package,
/// so after Restore every page's versions are still there and restorable.
@Test @MainActor func aNotebookRestoredFromRecentlyDeletedKeepsItsPageHistory() async throws {
    var f = try Fixture()
    let v = try await pageWithAVersion(&f)
    try f.store.trashNotebook(f.id)
    #expect(f.store.trashedNotebooks.contains { $0.id == f.id })
    try f.relaunch()
    try f.store.restoreNotebook(f.id)
    try f.relaunch()
    #expect(await f.doc.versions(of: f.page).map(\.id) == [v.id])
    try await f.doc.restore(v)
    #expect(try f.doc.content(for: f.page).elements.isEmpty)
}
