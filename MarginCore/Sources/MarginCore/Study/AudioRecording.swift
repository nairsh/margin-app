import CoreGraphics
import CryptoKit
import Foundation

/// One audio recording made in a notebook (M7, docs/study-ai.md). The audio file is an asset (`assets/<sha256>`);
/// this is its metadata, kept in the package's `audio.json`. The audio never changes after it is saved; a recording can
/// be renamed and deleted.
public struct AudioRecording: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var assetID: AssetRef.ID
    /// When the first audio sample was captured, on the same clock as `Stroke.startedAt`.
    public var startedAt: Date
    /// Seconds of audio, without the pauses.
    public var duration: TimeInterval
    /// Where recording was paused, in order; nil when it never was.
    public var pauses: [RecordingPause]?
    /// The person's own name for it. Saved beside it (`RecordingState.title`), so that a new name merges by itself.
    public var title: String?

    private enum CodingKeys: String, CodingKey { case id, assetID, startedAt, duration, pauses }

    public init(id: UUID = UUID(), assetID: AssetRef.ID, startedAt: Date, duration: TimeInterval, pauses: [RecordingPause] = [], title: String? = nil) {
        self.id = id
        self.assetID = assetID
        self.startedAt = startedAt
        self.duration = duration
        self.pauses = pauses.isEmpty ? nil : pauses
        self.title = title
    }

    private var validPauses: [RecordingPause] {
        (pauses ?? []).filter { $0.at.isFinite && $0.length.isFinite && $0.at >= 0 && $0.length > 0 }.sorted { $0.at < $1.at }
    }
    var endedAt: Date { startedAt.addingTimeInterval(duration + validPauses.reduce(0) { $0 + $1.length }) }

    /// Seconds into the audio at `date`. The clock on the wall runs on during a pause and the audio doesn't: every moment of
    /// a pause is the place where it was paused. Negative before the start.
    func time(at date: Date) -> TimeInterval {
        let elapsed = date.timeIntervalSince(startedAt)
        var paused: TimeInterval = 0
        for pause in validPauses {
            guard elapsed - paused > pause.at else { break }
            if elapsed - paused < pause.at + pause.length { return pause.at }
            paused += pause.length
        }
        return elapsed - paused
    }
}

/// Recording stood still for `length` seconds, `at` seconds into the audio.
public struct RecordingPause: Codable, Hashable, Sendable {
    public var at: TimeInterval
    public var length: TimeInterval

    public init(at: TimeInterval, length: TimeInterval) {
        self.at = at
        self.length = length
    }
}

/// Sync state of one recording. Stamps: "created" (the fixed value), "title", "deleted".
public struct RecordingState: Hashable, Sendable, Codable, SidecarItem {
    public var recording: AudioRecording
    /// The person's name for it; nil shows its date.
    public var title: String?
    public var deletedAt: Date?
    var stamps = ["created": Stamp.zero, "title": Stamp.zero]

    /// `recording.title` becomes the title.
    init(recording: AudioRecording, deletedAt: Date? = nil, stamps: [String: Stamp] = ["created": .zero, "title": .zero]) {
        self.recording = recording
        self.deletedAt = deletedAt
        self.stamps = stamps
        title = recording.title
        self.recording.title = nil
    }

    static let fileName = "audio.json"
    static let recordKind = RecordKey.Kind.recording
    /// A recording is never edited; it is a field only so corrupt input still converges.
    static let fields: [StampedField<RecordingState>] = [StampedField("created", \.recording), StampedField("title", \.title), StampedField("deleted", \.deletedAt)]
    var itemID: UUID { recording.id }
    /// A deleted recording no longer needs its audio (`sweepRecordingAudio` removes it).
    var assetIDs: [String] { deletedAt == nil ? [recording.assetID] : [] }

    public func joined(_ o: RecordingState) -> RecordingState {
        precondition(recording.id == o.recording.id, "joining different recordings")
        var r = self
        r.stamps = Self.fields.join(&r, stamps, with: o, o.stamps)
        return r
    }

    /// The recordings not deleted, oldest first.
    static func live(_ items: [RecordingState]) -> [AudioRecording] {
        items.filter { $0.deletedAt == nil }
            .map { item in var recording = item.recording; recording.title = item.title; return recording }
            .sorted { ($0.startedAt, $0.id.uuidString) < ($1.startedAt, $1.id.uuidString) }
    }
}

/// Where a moment sits in the audio.
public struct AudioPosition: Hashable, Sendable {
    public var recordingID: UUID
    /// Seconds from the start of the recording.
    public var time: TimeInterval
}

/// A stroke and where it sits in the audio.
public struct StrokeMoment: Hashable, Sendable {
    public var pageID: UUID
    var strokeID: UUID
    public var position: AudioPosition
}

/// Follow the page: from `start` seconds into a recording, the writing was on `pageID`, until the next visit starts.
public struct PageVisit: Hashable, Sendable {
    public var pageID: UUID
    public var start: TimeInterval

    public init(pageID: UUID, start: TimeInterval) {
        self.pageID = pageID
        self.start = start
    }
}

/// Audio replay logic: pure functions over recordings and strokes. Strokes and audio are matched by wall-clock
/// time (`Stroke.startedAt`, `AudioRecording.startedAt`), so the arithmetic here is exact; drift can only come
/// from how the App stamps those two dates (see the contract in docs/study-ai.md).
public enum AudioSync {
    /// Slack at a recording's edges (the acceptance bound on drift): a stroke up to 200 ms before the first sample
    /// or after the last still belongs to the recording, pinned to its start or end.
    public static let tolerance: TimeInterval = 0.2

    /// The recording that was running when the stroke began, and the stroke's time in it. When recordings overlap
    /// (they shouldn't), the later-started one wins. nil for a stroke without `startedAt` or outside every recording.
    public static func position(of stroke: Stroke, in recordings: [AudioRecording]) -> AudioPosition? {
        guard let start = stroke.startedAt else { return nil }
        let covering = recordings.filter { r in
            r.duration.isFinite && r.duration >= 0
                && start >= r.startedAt.addingTimeInterval(-tolerance) && start <= r.endedAt.addingTimeInterval(tolerance)
        }
        guard let r = covering.max(by: { ($0.startedAt, $0.id.uuidString) < ($1.startedAt, $1.id.uuidString) }) else { return nil }
        return AudioPosition(recordingID: r.id, time: min(max(r.time(at: start), 0), r.duration))
    }

    /// Follow mode: whether the stroke is on the page `time` seconds into `recording`. Ink without a start time,
    /// written before that moment, or written after the recording ended shows; ink written during the recording
    /// appears when playback reaches it (a stroke in the end tolerance is pinned to the end, like `position(of:in:)`).
    public static func isVisible(_ stroke: Stroke, at time: TimeInterval, in recording: AudioRecording) -> Bool {
        guard let start = stroke.startedAt, start <= recording.endedAt.addingTimeInterval(tolerance) else { return true }
        return min(recording.time(at: start), recording.duration) <= time
    }

    /// Follow mode for a whole page: the ids of the strokes to draw at `time`.
    public static func visibleStrokeIDs(in content: PageContent, at time: TimeInterval, in recording: AudioRecording) -> Set<UUID> {
        var ids: Set<UUID> = []
        for case .stroke(let s) in content.elements where isVisible(s, at: time, in: recording) { ids.insert(s.id) }
        return ids
    }

    /// Jump-to-key-moments: the first stroke written during the recording, and every stroke that starts after a pause
    /// in writing of at least `minGap` seconds, sorted by time. Pass every page written on during the recording.
    public static func keyMoments(in pages: [PageContent], recording: AudioRecording, minGap: TimeInterval = 3) -> [StrokeMoment] {
        var timed: [(moment: StrokeMoment, end: TimeInterval)] = []
        for page in pages {
            for case .stroke(let s) in page.elements {
                guard let p = position(of: s, in: [recording]) else { continue }
                let length = TimeInterval(s.points.last?.timeOffset ?? 0)
                timed.append((StrokeMoment(pageID: page.pageID, strokeID: s.id, position: p),
                              p.time + (length.isFinite ? max(length, 0) : 0)))
            }
        }
        timed.sort { ($0.moment.position.time, $0.moment.strokeID.uuidString) < ($1.moment.position.time, $1.moment.strokeID.uuidString) }
        var out: [StrokeMoment] = [], lastEnd = -TimeInterval.infinity
        for t in timed {
            if t.moment.position.time - lastEnd >= minGap { out.append(t.moment) }
            lastEnd = max(lastEnd, t.end)
        }
        return out
    }

    /// Tap-to-seek: the topmost stroke under the tap that was written during a recording, and where it starts.
    public static func seek(tapAt point: CGPoint, radius: CGFloat = 8, in content: PageContent,
                            recordings: [AudioRecording]) -> StrokeMoment? {
        let hit = Set(PageEditing.strokeIDs(hitBy: [point], radius: radius, in: content.elements))
        for case .stroke(let s) in content.elements.reversed() where hit.contains(s.id) {
            if let p = position(of: s, in: recordings) { return StrokeMoment(pageID: content.pageID, strokeID: s.id, position: p) }
        }
        return nil
    }

    /// Follow the page: where the writing went during `recording`, in time order. A visit starts with the first stroke
    /// on a page after writing elsewhere (or the first stroke of all). Strokes are ordered by start time, so when
    /// strokes on two pages overlap the later-started one counts; ties break on stroke id, never on input order.
    /// Ink without a start time or outside the recording is skipped. Pass every page written on during the recording.
    public static func pageVisits(in pages: [PageContent], recording: AudioRecording) -> [PageVisit] {
        var timed: [(time: TimeInterval, key: String, pageID: UUID)] = []
        for page in pages {
            for case .stroke(let s) in page.elements {
                guard let p = position(of: s, in: [recording]) else { continue }
                timed.append((p.time, s.id.uuidString, page.pageID))
            }
        }
        timed.sort { ($0.time, $0.key) < ($1.time, $1.key) }
        var visits: [PageVisit] = []
        for t in timed {
            if visits.last?.pageID == t.pageID { continue }
            visits.append(PageVisit(pageID: t.pageID, start: t.time))
        }
        return visits
    }

    /// Whether any ink on the page was written during `recording`.
    public static func isWritten(_ page: PageContent, during recording: AudioRecording) -> Bool {
        page.elements.contains {
            if case .stroke(let s) = $0 { position(of: s, in: [recording]) != nil } else { false }
        }
    }

    /// Follow the page: the page being written `time` seconds in, i.e. the page of the latest stroke that started at
    /// or before `time`. It stays on that page through pauses and after the last stroke. nil before the first stroke,
    /// with no visits, or for a time that isn't a number. `visits` comes from `pageVisits(in:recording:)`.
    public static func writingPage(at time: TimeInterval, in visits: [PageVisit]) -> UUID? {
        // Binary search for the first visit that starts after `time`; playback asks ten times a second.
        var low = 0
        var high = visits.count
        while low < high {
            let mid = (low + high) / 2
            if visits[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : visits[low - 1].pageID
    }
}

// MARK: Storage

extension Layout {
    /// `storeAsset` for a file that may be large (an hour of audio): copied beside its final name first, then the
    /// copy is hashed in 1 MiB pieces (never loaded whole) and moved to its hash name. Hashing the copy means a
    /// source that is still changing can't end up under the wrong hash, and a crash never leaves a half file
    /// under a hash name.
    static func storeAsset(fileAt src: URL, kind: AssetRef.Kind, in package: URL) throws -> AssetRef {
        let fm = FileManager.default, dir = assetsDir(package)
        // Never create the package itself, so a purged notebook can't reappear.
        if !fm.fileExists(atPath: dir.path) { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
        let tmp = dir.appending(path: ".\(UUID().uuidString).tmp")
        try fm.copyItem(at: src, to: tmp)
        defer { try? fm.removeItem(at: tmp) }   // a no-op once moved
        var sha = SHA256(), count = 0
        do {
            let handle = try FileHandle(forReadingFrom: tmp)
            defer { try? handle.close() }
            while let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty {
                sha.update(data: piece)
                count += piece.count
            }
            // On the disk before it gets its name and the caller deletes the original (ADR-033).
            try handle.synchronize()
        }
        let ref = AssetRef(id: sha.finalize().hex, kind: kind, byteCount: count)
        let url = dir.appending(path: ref.id)
        if fm.fileExists(atPath: url.path) { return ref }
        do { try fm.moveItem(at: tmp, to: url) } catch {
            if !fm.fileExists(atPath: url.path) { throw error }   // lost a race to the same bytes: fine
        }
        return ref
    }
}

extension LibraryStore {
    /// Live recordings of a notebook, oldest first.
    public func recordings(in notebookID: UUID) throws -> [AudioRecording] {
        RecordingState.live(try sidecar(notebookID))
    }

    /// Stores a finished recording: copies the audio file into the notebook's assets (the source file is left in
    /// place) and adds it to `audio.json`. `startedAt` is when the first sample was captured, on the clock that
    /// stamps `Stroke.startedAt`; `duration` comes from the App's audio framework (core has no AVFoundation).
    /// Saving an `id` that is already in the notebook adds nothing and doesn't need the file any more, so a save can
    /// be repeated after a crash; a recording deleted since stays deleted.
    @discardableResult
    public func addRecording(notebookID: UUID, fileAt url: URL, startedAt: Date, duration: TimeInterval, pauses: [RecordingPause] = [], id: UUID = UUID()) throws -> AudioRecording {
        let package = Layout.package(rootURL, notebookID)
        let items: [RecordingState] = try sidecar(notebookID)   // the notebook must exist
        let known = items.first { $0.recording.id == id }
        if let known, known.deletedAt != nil || isDownloaded(known.recording, in: notebookID) { return known.recording }
        let asset = try Layout.storeAsset(fileAt: url, kind: .audio, in: package)
        if let known, known.recording.assetID == asset.id { return known.recording }   // its audio was missing; now it's back
        let recording = AudioRecording(id: known == nil ? id : UUID(), assetID: asset.id, startedAt: startedAt,
                                       duration: duration.isFinite ? max(duration, 0) : 0, pauses: pauses)
        try updateSidecar(notebookID) { (items: inout [RecordingState]) in items.append(RecordingState(recording: recording)) }
        return recording
    }

    /// An empty name goes back to the date.
    public func renameRecording(_ id: UUID, in notebookID: UUID, to title: String) throws {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        try updateSidecarItem(id, in: notebookID) { (item: inout RecordingState) in item.title = name.isEmpty ? nil : name }
    }

    /// Leaves a tombstone and removes the audio if nothing else uses it (`sweepRecordingAudio`).
    public func deleteRecording(_ id: UUID, in notebookID: UUID, at date: Date = .now) throws {
        try updateSidecarItem(id, in: notebookID) { (item: inout RecordingState) in item.deletedAt = date }
        _ = try? sweepRecordingAudio(notebookID)   // the delete stands even if the sweep can't run now
    }

    /// Saves a finished recording. If sync purged its notebook while it ran, the audio is kept instead: in the
    /// notebook's recovered copy, or else in a new notebook "<title> (Recovered)". `recovered` says which happened.
    @discardableResult
    public func saveRecording(notebookID: UUID, fileAt url: URL, startedAt: Date, duration: TimeInterval,
                              pauses: [RecordingPause] = [], title: String, id: UUID = UUID()) throws -> (notebookID: UUID, recording: AudioRecording, recovered: Bool) {
        if summaries[notebookID] != nil {
            return (notebookID, try addRecording(notebookID: notebookID, fileAt: url, startedAt: startedAt, duration: duration, pauses: pauses, id: id), false)
        }
        let copy = try recoveredCopies[notebookID].flatMap { summaries[$0] != nil ? $0 : nil }
            ?? createNotebook(title: title + RecoveryNotice.titleSuffix, coverColor: .black).id
        recoveredCopies[notebookID] = copy
        return (copy, try addRecording(notebookID: copy, fileAt: url, startedAt: startedAt, duration: duration, pauses: pauses, id: id), true)
    }

    /// False while a synced recording's audio hasn't arrived yet (its record comes before its asset).
    public func isDownloaded(_ recording: AudioRecording, in notebookID: UUID) -> Bool {
        FileManager.default.fileExists(atPath: Layout.assetsDir(Layout.package(rootURL, notebookID)).appending(path: recording.assetID).path)
    }

    /// Removes the audio of deleted recordings that no live recording, page element (live or removed) or PDF page
    /// uses, under the notebook's writer lock, and deletes its server record. Returns the asset ids removed.
    /// ponytail: page history is not read: it holds only element values, and an image never has an audio file's
    /// bytes (same hash). Read the versions if assets other than audio ever become sweepable.
    @discardableResult
    func sweepRecordingAudio(_ notebookID: UUID) throws -> Set<String> {
        let items: [RecordingState] = try sidecar(notebookID)
        let live = Set(items.filter { $0.deletedAt == nil }.map(\.recording.assetID))
        let dead = Set(items.filter { $0.deletedAt != nil }.map(\.recording.assetID)).subtracting(live)
        guard !dead.isEmpty else { return [] }
        let doc = try openNotebook(notebookID, touch: false)
        let used = RecordMapper.allKeys(notebook: doc.notebook, content: { try doc.peekContent($0) })
        let removed = try doc.writer.removeAssets(dead.filter { !used.contains(.asset(notebookID, sha: $0)) }, in: doc.packageURL)
        guard !removed.isEmpty else { return [] }
        sync.markDeletes(removed.map { RecordKey.asset(notebookID, sha: $0) })
        try sync.persist()
        return removed
    }
}
