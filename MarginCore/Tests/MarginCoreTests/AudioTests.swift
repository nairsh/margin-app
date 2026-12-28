import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// MARK: Stroke.startedAt (format, history blob, sync, export)

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)   // whole seconds: exact in ISO 8601 ms

private func timedStroke(_ startedAt: Date?, id: UUID = UUID(), x: Float = 0) -> Stroke {
    Stroke(id: id, tool: .pen, color: .black, width: 2,
           points: (0..<4).map { StrokePoint(x: x + Float($0) * 10, y: 5, timeOffset: Float($0) * 0.1) }, startedAt: startedAt)
}

@Test func startedAtIsOptionalAndOldStrokesEncodeAsBefore() throws {
    let old = timedStroke(nil)
    let json = String(decoding: canonicalJSON(CanvasElement.stroke(old)), as: UTF8.self)
    #expect(!json.contains("startedAt"), "a stroke without startedAt writes no new key")
    let timed = timedStroke(t0.addingTimeInterval(0.123))
    let back = try JSONDecoder().decode(CanvasElement.self, from: JSONEncoder().encode(CanvasElement.stroke(timed)))
    #expect(back == .stroke(timed))
    // A pre-M7 file (no key) decodes with nil.
    let decodedOld = try JSONDecoder().decode(CanvasElement.self, from: Data(json.utf8))
    guard case .stroke(let s) = decodedOld else { Issue.record("not a stroke"); return }
    #expect(s.startedAt == nil)
}

@Test func historyBlobCarriesStartedAt() throws {
    let id = UUID()
    let old = CanvasElement.stroke(timedStroke(nil, id: id))
    let timed = CanvasElement.stroke(timedStroke(t0, id: id))
    #expect(ElementBlob.ref(old) != ElementBlob.ref(timed))
    #expect(!ElementBlob.sameBits(old, timed), "the memo shortcut sees startedAt")
    for e in [old, timed] {
        let blob = ElementBlob.encode(e)
        #expect(ElementBlob.ref(e) == Ref(of: blob))
        #expect(try ElementBlob.decode(blob) == e)
    }
    #expect(throws: BinaryError.unsupportedVersion(7)) { try ElementBlob.decode(Data([7, 0])) }
}

@Test func erasedPiecesAndDuplicatesKeepStartedAt() {
    let s = timedStroke(t0)
    let pieces = PageEditing.pixelErase(stroke: s, eraserPoints: [CGPoint(x: 15, y: 5)], radius: 2)
    #expect(pieces.count == 2)
    #expect(pieces.allSatisfy { $0.startedAt == t0 })
    guard case .stroke(let copy) = CanvasElement.stroke(s).withNewID() else { Issue.record("not a stroke"); return }
    #expect(copy.id != s.id && copy.startedAt == t0 && copy.points == s.points)
}

@Test func syncJoinTreatsStartedAtAsGeometry() {
    let id = UUID()
    let a = CanvasElement.stroke(timedStroke(nil, id: id)), b = CanvasElement.stroke(timedStroke(t0, id: id))
    #expect(a.differs(.geometry, from: b))
    #expect(!a.differs(.style, from: b))
    guard case .stroke(let spliced) = a.splice(.geometry, from: b) else { Issue.record("not a stroke"); return }
    #expect(spliced.startedAt == t0)
}

@Test func exportCarriesStartedAt() throws {
    let s = timedStroke(t0.addingTimeInterval(0.25))
    let dto = ExportFormat.element(.stroke(s))
    #expect(dto.startedAt == "2026-05-09T06:13:20.250Z")
    let back = try ExportFormat.element(dto, id: s.id, asset: { $0 })
    #expect(back == .stroke(s))
    #expect(ExportFormat.element(.stroke(timedStroke(nil))).startedAt == nil)
}

// MARK: Shared helpers for the M7 join-law tests

/// Register writes: distinct stamps, except the last two values tied on one migration stamp (the only real ties).
func registerWrites<V>(_ values: [V], _ rng: inout SplitMix64) -> [(V, Stamp)] {
    var list = values.map { ($0, Stamp(millis: UInt64.random(in: 1...1_000_000, using: &rng), counter: 0,
                                       replica: UInt64.random(in: 1...UInt64.max, using: &rng))) }
    let tie = Stamp(millis: UInt64.random(in: 1...1_000_000, using: &rng), counter: 0, replica: 0)
    list[list.count - 1].1 = tie
    list[list.count - 2].1 = tie
    return list
}

func checkJoinLaws<T: Equatable>(_ seed: UInt64, _ make: (inout SplitMix64) -> T, _ join: (T, T) -> T,
                                 sourceLocation: SourceLocation = #_sourceLocation) {
    var rng = SplitMix64(seed: seed &+ 7_919)
    let a = make(&rng), b = make(&rng), c = make(&rng)
    #expect(join(a, b) == join(b, a), "commutative, seed \(seed)", sourceLocation: sourceLocation)
    #expect(join(join(a, b), c) == join(a, join(b, c)), "associative, seed \(seed)", sourceLocation: sourceLocation)
    #expect(join(a, a) == a, "idempotent, seed \(seed)", sourceLocation: sourceLocation)
}

// MARK: Replay logic

private let lecture = AudioRecording(assetID: String(repeating: "a", count: 64), startedAt: t0, duration: 60)

private func page(_ strokes: [Stroke]) -> PageContent { PageContent(pageID: UUID(), elements: strokes.map { .stroke($0) }) }

@Test func strokesMapToAudioTimeWithinTolerance() {
    #expect(AudioSync.position(of: timedStroke(nil), in: [lecture]) == nil)
    #expect(AudioSync.position(of: timedStroke(t0 - 10), in: [lecture]) == nil)
    #expect(AudioSync.position(of: timedStroke(t0 + 5), in: [lecture]) == AudioPosition(recordingID: lecture.id, time: 5))
    // Within 200 ms of the edges: pinned to the start or end. Further out: not in the recording.
    #expect(AudioSync.position(of: timedStroke(t0 - 0.1), in: [lecture])?.time == 0)
    #expect(AudioSync.position(of: timedStroke(t0 + 60.1), in: [lecture])?.time == 60)
    #expect(AudioSync.position(of: timedStroke(t0 + 60.5), in: [lecture]) == nil)
    // Overlapping recordings: the later-started one wins.
    let second = AudioRecording(assetID: lecture.assetID, startedAt: t0 + 4, duration: 10)
    #expect(AudioSync.position(of: timedStroke(t0 + 5), in: [lecture, second]) == AudioPosition(recordingID: second.id, time: 1))
    // A broken duration (untrusted input) never matches.
    let broken = AudioRecording(assetID: lecture.assetID, startedAt: t0, duration: .nan)
    #expect(AudioSync.position(of: timedStroke(t0 + 5), in: [broken]) == nil)
}

@Test func followModeShowsInkWrittenSoFar() {
    let old = timedStroke(nil), before = timedStroke(t0 - 10), early = timedStroke(t0 + 5), late = timedStroke(t0 + 20)
    let content = page([old, before, early, late])
    #expect(AudioSync.visibleStrokeIDs(in: content, at: 6, in: lecture) == [old.id, before.id, early.id])
    #expect(AudioSync.visibleStrokeIDs(in: content, at: 0, in: lecture) == [old.id, before.id])
    #expect(AudioSync.visibleStrokeIDs(in: content, at: 60, in: lecture).count == 4)
    // Ink written after the recording ended always shows; ink in the end tolerance appears at the end.
    let after = timedStroke(t0 + 600), edge = timedStroke(t0 + 60.1)
    let later = page([after, edge])
    #expect(AudioSync.visibleStrokeIDs(in: later, at: 0, in: lecture) == [after.id])
    #expect(AudioSync.visibleStrokeIDs(in: later, at: 60, in: lecture) == [after.id, edge.id])
}

@Test func keyMomentsAreWritingAfterPauses() {
    // Each stroke lasts 0.3 s (timeOffsets 0...0.3).
    let a = timedStroke(t0 - 0.1), b = timedStroke(t0 + 5), c = timedStroke(t0 + 5.5), d = timedStroke(t0 + 20)
    let e = timedStroke(t0 + 60.1), outside = timedStroke(t0 + 90), untimed = timedStroke(nil)
    let p1 = page([b, untimed, a]), p2 = page([outside, d, c, e])
    let moments = AudioSync.keyMoments(in: [p1, p2], recording: lecture, minGap: 3)
    #expect(moments.map(\.strokeID) == [a.id, b.id, d.id, e.id])
    #expect(moments.map(\.position.time) == [0, 5, 20, 60])
    #expect(moments.map(\.pageID) == [p1.pageID, p1.pageID, p2.pageID, p2.pageID])
    #expect(AudioSync.keyMoments(in: [p1, p2], recording: lecture, minGap: 100).map(\.strokeID) == [a.id])
}

@Test func tappingInkSeeksToWhenItWasWritten() {
    let under = timedStroke(t0 + 5), top = timedStroke(t0 + 7), far = timedStroke(t0 + 9, x: 300), untimed = timedStroke(nil, x: 600)
    let content = page([under, top, far, untimed])
    let hit = AudioSync.seek(tapAt: CGPoint(x: 15, y: 5), in: content, recordings: [lecture])
    #expect(hit == StrokeMoment(pageID: content.pageID, strokeID: top.id, position: AudioPosition(recordingID: lecture.id, time: 7)))
    #expect(AudioSync.seek(tapAt: CGPoint(x: 310, y: 6), in: content, recordings: [lecture])?.position.time == 9)
    #expect(AudioSync.seek(tapAt: CGPoint(x: 610, y: 5), in: content, recordings: [lecture]) == nil, "ink without a time")
    #expect(AudioSync.seek(tapAt: CGPoint(x: 15, y: 400), in: content, recordings: [lecture]) == nil, "no ink there")
}

@Test func followThePageTracksWritingAcrossPagesThroughGaps() {
    // Page 1 at 2 s and 3 s, page 2 at 10 s, a pause, then page 1 again at 20 s.
    let p1 = page([timedStroke(t0 + 2), timedStroke(t0 + 3), timedStroke(t0 + 20)]), p2 = page([timedStroke(t0 + 10)])
    let visits = AudioSync.pageVisits(in: [p1, p2], recording: lecture)
    #expect(visits == [PageVisit(pageID: p1.pageID, start: 2), PageVisit(pageID: p2.pageID, start: 10),
                       PageVisit(pageID: p1.pageID, start: 20)])
    #expect(AudioSync.pageVisits(in: [p2, p1], recording: lecture) == visits, "input order doesn't matter")
    #expect(AudioSync.isWritten(p1, during: lecture))
    #expect(!AudioSync.isWritten(PageContent(pageID: UUID()), during: lecture))
    let expected: [(TimeInterval, UUID?)] = [(0, nil), (1.99, nil), (2, p1.pageID), (9.9, p1.pageID), (10, p2.pageID),
                                             (15, p2.pageID), (19.99, p2.pageID), (20, p1.pageID), (60, p1.pageID), (500, p1.pageID)]
    for (time, pageID) in expected {
        #expect(AudioSync.writingPage(at: time, in: visits) == pageID, "at \(time) s")
    }
    #expect(AudioSync.writingPage(at: .nan, in: visits) == nil)
}

@Test func followThePageOverlapsTiesAndOtherRecordings() {
    // Overlap: a long stroke on page 1 starts at 5 s, a stroke on page 2 starts at 5.5 s while it is still going.
    let long = Stroke(tool: .pen, color: .black, width: 2,
                      points: (0..<4).map { StrokePoint(x: Float($0) * 10, y: 5, timeOffset: Float($0) * 2) }, startedAt: t0 + 5)
    let p1 = page([long]), p2 = page([timedStroke(t0 + 5.5)])
    let visits = AudioSync.pageVisits(in: [p1, p2], recording: lecture)
    #expect(visits.map(\.pageID) == [p1.pageID, p2.pageID])
    #expect(AudioSync.writingPage(at: 5.6, in: visits) == p2.pageID, "the later-started stroke counts")
    // Two strokes starting at the same moment on two pages: the same answer whatever the input order.
    let a = page([timedStroke(t0 + 8)]), b = page([timedStroke(t0 + 8)])
    #expect(AudioSync.pageVisits(in: [a, b], recording: lecture) == AudioSync.pageVisits(in: [b, a], recording: lecture))
    #expect(AudioSync.pageVisits(in: [a, b], recording: lecture).count == 2)
    // Only this recording's writing counts: ink before, after, untimed, or in another recording is skipped; the
    // edge tolerance pins to the start.
    let second = AudioRecording(assetID: lecture.assetID, startedAt: t0 + 120, duration: 30)
    let mixed = page([timedStroke(nil), timedStroke(t0 - 10), timedStroke(t0 + 125), timedStroke(t0 + 90)])
    let edge = page([timedStroke(t0 - 0.1)])
    let lectureVisits = AudioSync.pageVisits(in: [mixed, edge], recording: lecture)
    #expect(lectureVisits == [PageVisit(pageID: edge.pageID, start: 0)])
    #expect(AudioSync.writingPage(at: 0, in: lectureVisits) == edge.pageID)
    #expect(AudioSync.pageVisits(in: [mixed, edge], recording: second) == [PageVisit(pageID: mixed.pageID, start: 5)])
}

@Test func followThePageWithNoTimedInkFollowsNothing() {
    let untimed = page([timedStroke(nil), timedStroke(nil)])
    #expect(AudioSync.pageVisits(in: [untimed, page([])], recording: lecture).isEmpty)
    #expect(AudioSync.pageVisits(in: [], recording: lecture).isEmpty)
    #expect(AudioSync.writingPage(at: 30, in: []) == nil)
    // A single visit: nothing before it, that page from then on.
    let only = page([timedStroke(t0 + 4)])
    let visits = AudioSync.pageVisits(in: [only], recording: lecture)
    #expect(AudioSync.writingPage(at: 3.9, in: visits) == nil)
    #expect(AudioSync.writingPage(at: 4, in: visits) == only.pageID)
}

@Test func recordingStateJoinLaws() {
    let id = UUID()
    for seed in 0..<200 as Range<UInt64> {
        var r = SplitMix64(seed: seed)
        let created = registerWrites([0.0, 10, 20, 30].map { AudioRecording(id: id, assetID: "x", startedAt: t0, duration: $0) }, &r)
        let deleted: [(Date?, Stamp)] = registerWrites([nil, t0, nil, t0 + 1], &r)
        checkJoinLaws(seed, { (rng: inout SplitMix64) -> RecordingState in
            let (rec, cs) = created.randomElement(using: &rng)!, (del, ds) = deleted.randomElement(using: &rng)!
            return RecordingState(recording: rec, deletedAt: del, stamps: ["created": cs, "deleted": ds])
        }, { $0.joined($1) })
    }
}

// MARK: Storage, export, import

/// A file as the recorder leaves it.
private func audioFile(_ count: Int = 4_000) throws -> (url: URL, bytes: Data) {
    let url = testTempURL("MarginAudioTests", suffix: ".m4a", isDirectory: false)
    let bytes = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ ($0 >> 9)) })
    try bytes.write(to: url)
    return (url, bytes)
}

@Test @MainActor func recordingsAreAssetsWithTombstonesAndRefuseNewerFiles() throws {
    let store = try freshStore(), root = store.rootURL
    let nb = try store.createNotebook(title: "Lecture", coverColor: .black)
    let (file, bytes) = try audioFile((3 << 20) + 17)   // over 3 MiB: hashed in several pieces

    let rec = try store.addRecording(notebookID: nb.id, fileAt: file, startedAt: t0, duration: 61.5)
    #expect(rec.assetID == AssetRef(data: bytes, kind: .audio).id)
    let package = Layout.package(root, nb.id), assets = Layout.assetsDir(package)
    #expect(try Data(contentsOf: assets.appending(path: rec.assetID)) == bytes)
    #expect(FileManager.default.fileExists(atPath: file.path), "the source file is left in place")
    #expect(try store.recordings(in: nb.id) == [rec])

    let again = try store.addRecording(notebookID: nb.id, fileAt: file, startedAt: t0 + 100, duration: 61.5)
    #expect(again.assetID == rec.assetID)
    #expect(try FileManager.default.contentsOfDirectory(atPath: assets.path).filter { !$0.hasPrefix(".") } == [rec.assetID])

    try store.deleteRecording(rec.id, in: nb.id)
    #expect(try freshStore(root).recordings(in: nb.id) == [again])
    let states: [RecordingState] = try Sidecar.read(package)
    let gone = try #require(states.first(where: { $0.recording.id == rec.id }))
    #expect(states.count == 2 && gone.deletedAt != nil)
    #expect((gone.stamps["deleted"] ?? .zero) > (gone.stamps["created"] ?? .zero))

    let missing = UUID()
    #expect(throws: StorageError.notebookNotFound(missing)) { try store.recordings(in: missing) }
    let newer = Data(#"{"format":2,"items":[]}"#.utf8)
    try newer.write(to: package.appending(path: RecordingState.fileName))
    #expect(throws: StorageError.unsupportedFormatVersion(found: 2, supported: 1)) { try store.deleteRecording(again.id, in: nb.id) }
    #expect(try Data(contentsOf: package.appending(path: RecordingState.fileName)) == newer, "never overwritten")
}

@Test @MainActor func audioExportsAsAssetPlusTimelineAndImportsBack() async throws {
    let store = try freshStore()
    let (doc, p) = try store.newNotebook("Lecture"), nb = doc.notebook
    let first = timedStroke(t0 + 2), second = timedStroke(t0 + 10, x: 100), untimed = timedStroke(nil, x: 200)
    try doc.apply(.add([.stroke(second), .stroke(first), .stroke(untimed)]), to: p)
    let (file, bytes) = try audioFile()
    let rec = try store.addRecording(notebookID: nb.id, fileAt: file, startedAt: t0, duration: 30)

    // PDFs left out on purpose: audio is still included.
    let bundle = try await NotebookExporter.exportBundle(try store.exportSource(nb.id), into: store.rootURL, includePDFs: false)
    let manifest = try ExportFormat.decoder().decode(ExportFormat.Manifest.self, from: Data(contentsOf: bundle.appending(path: "manifest.json")))
    #expect(manifest.assets.contains { $0.id == rec.assetID && $0.kind == "audio" && $0.included })
    #expect(try Data(contentsOf: bundle.appending(path: "assets/\(rec.assetID)")) == bytes)
    let timeline = try ExportFormat.decoder().decode(ExportFormat.TimelineDTO.self, from: Data(contentsOf: bundle.appending(path: "audio.json")))
    let r = try #require(timeline.recordings.first)
    #expect(timeline.recordings.count == 1 && r.id == rec.id && r.asset == rec.assetID && r.duration == 30)
    #expect(r.startedAt == ExportFormat.date(t0))
    #expect(r.strokes.map(\.id) == [first.id, second.id])
    #expect(r.strokes.map(\.at) == [2, 10])
    #expect(r.strokes.allSatisfy { $0.page == 1 })

    let imported = try await store.importBundle(at: bundle).notebook
    let recs = try store.recordings(in: imported.id)
    #expect(recs.count == 1)
    #expect(recs.first.map { $0.id != rec.id && $0.assetID == rec.assetID && $0.startedAt == t0 && $0.duration == 30 } == true)
    let copy = try store.openNotebook(imported.id)
    let starts = try copy.content(for: copy.notebook.pages[0].id).elements.map { e -> Date? in
        if case .stroke(let s) = e { return s.startedAt }
        return nil
    }
    #expect(starts == [t0 + 10, t0 + 2, nil])
}

@Test @MainActor func duplicateCopiesRecordingsAndCards() throws {
    let store = try freshStore(), root = store.rootURL
    let nb = try store.createNotebook(title: "Lecture", coverColor: .black)
    let page = try store.openNotebook(nb.id).notebook.pages[0].id
    let file = try audioFile().url
    let rec = try store.addRecording(notebookID: nb.id, fileAt: file, startedAt: t0, duration: 30)
    let gone = try store.addRecording(notebookID: nb.id, fileAt: file, startedAt: t0 + 60, duration: 5)
    try store.deleteRecording(gone.id, in: nb.id)
    let card = Card(front: "Q", back: "A", source: CardSource(pageID: page, rect: CGRect(x: 1, y: 2, width: 3, height: 4)), createdAt: t0)
    try store.addCards([card], to: nb.id)
    try store.review(card.id, grade: .good, in: nb.id, now: t0)
    let package = Layout.package(root, nb.id)
    let before = try [RecordingState.fileName, CardState.fileName].map { try Data(contentsOf: package.appending(path: $0)) }

    let copy = try store.openNotebook(store.duplicateNotebook(nb.id).id)
    let recs = try store.recordings(in: copy.notebook.id)
    #expect(recs.count == 1, "the deleted recording isn't copied")
    #expect(recs.first.map { $0.id != rec.id && $0.assetID == rec.assetID && $0.startedAt == t0 && $0.duration == 30 } == true)
    #expect(FileManager.default.fileExists(atPath: copy.assetURL(rec.assetID).path))
    let cards = try store.cards(in: copy.notebook.id)
    #expect(cards.count == 1)
    #expect(cards.first.map { $0.card.id != card.id && $0.card.front == "Q" && $0.review.repetitions == 1 } == true)
    #expect(cards.first?.card.source == CardSource(pageID: copy.notebook.pages[0].id, rect: CGRect(x: 1, y: 2, width: 3, height: 4)))
    #expect(try [RecordingState.fileName, CardState.fileName].map { try Data(contentsOf: package.appending(path: $0)) } == before, "source untouched")
}

@Test @MainActor func aRecordingRunningWhenSyncPurgesItsNotebookIsKeptInARecoveredCopy() throws {
    let store = try freshStore()
    let nb = try store.createNotebook(title: "Lecture", coverColor: .black).id
    let file = try audioFile().url
    #expect(try !store.saveRecording(notebookID: nb, fileAt: file, startedAt: t0, duration: 3, title: "Lecture").recovered)

    try store.purgeNotebook(nb)   // what a remote purge does here while the recorder runs
    let kept = try store.saveRecording(notebookID: nb, fileAt: file, startedAt: t0 + 10, duration: 5, title: "Lecture")
    #expect(kept.recovered && kept.notebookID != nb)
    #expect(store.notebooks.first { $0.id == kept.notebookID }?.title == "Lecture (Recovered)")
    #expect(try store.recordings(in: kept.notebookID) == [kept.recording])
    #expect(store.isDownloaded(kept.recording, in: kept.notebookID))
    // A second one goes to the same copy; a copy sync made is used first.
    let again = try store.saveRecording(notebookID: nb, fileAt: file, startedAt: t0 + 20, duration: 1, title: "Lecture")
    #expect(again.notebookID == kept.notebookID)
    let other = UUID(), synced = try store.createNotebook(title: "Other (Recovered)", coverColor: .black).id
    store.recoveredCopies[other] = synced
    #expect(try store.saveRecording(notebookID: other, fileAt: file, startedAt: t0, duration: 1, title: "Other").notebookID == synced)
}

@Test @MainActor func aSyncedRecordingWaitsForItsAudioThenPlays() async throws {
    let a = try freshStore(), b = try freshStore()
    let nb = try a.createNotebook(title: "Lecture", coverColor: .black).id
    _ = await b.applyIncoming(try sendAll(a))
    let file = try audioFile().url
    let rec = try a.addRecording(notebookID: nb, fileAt: file, startedAt: t0, duration: 3)
    let records = try sendAll(a)
    _ = await b.applyIncoming(records.filter { $0.key.kind != .asset })
    #expect(try b.recordings(in: nb) == [rec])
    #expect(!b.isDownloaded(rec, in: nb))   // the App shows "Waiting for download"
    _ = await b.applyIncoming(records.filter { $0.key.kind == .asset })
    #expect(b.isDownloaded(rec, in: nb))
}

@Test @MainActor func deletedRecordingAudioIsRemovedThroughTheWriterAndOnEveryDevice() async throws {
    let a = try freshStore(), b = try freshStore()
    let nb = try a.createNotebook(title: "Lecture", coverColor: .black).id
    let file = try audioFile().url
    let one = try a.addRecording(notebookID: nb, fileAt: file, startedAt: t0, duration: 3)
    let two = try a.addRecording(notebookID: nb, fileAt: file, startedAt: t0 + 9, duration: 3)   // the same audio
    _ = await b.applyIncoming(try sendAll(a))
    #expect(b.isDownloaded(two, in: nb))

    try a.deleteRecording(one.id, in: nb)
    #expect(a.isDownloaded(two, in: nb))   // still used
    try a.deleteRecording(two.id, in: nb)
    #expect(!a.isDownloaded(two, in: nb))
    let asset = RecordKey.asset(nb, sha: two.assetID)
    #expect(a.sync.pendingDeletes.contains(asset) && !a.allSyncKeys().contains(asset))

    // The other device removes its copy at its next GC, once it has the deletes.
    _ = await b.applyIncoming(try sendAll(a))
    #expect(b.isDownloaded(two, in: nb))
    try b.collectTombstones()
    #expect(!b.isDownloaded(two, in: nb))
}
