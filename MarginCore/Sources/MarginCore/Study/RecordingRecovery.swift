import Foundation

// Audio files that never made it into their notebook (THE-12): the app was killed while recording, or saving failed
// (a full disk). The file's name says where it belongs; a sweep at launch puts it there or keeps it in a list.
// A file is removed only once its audio is in a notebook. A recording runs as `.aac`, which a crash can't make
// unreadable, and is turned into the `.m4a` notebooks keep when it stops or is recovered (`RecordingRecovery.finish`).

/// The name of a recording's file while it runs and until it is saved:
/// `Recording-<notebook id>-<recording id>-<milliseconds since 1970>.aac`, then the same with `.m4a`.
public struct RecordingFile: Hashable, Sendable {
    public enum Stage: String, CaseIterable, Sendable { case running = ".aac", finished = ".m4a" }
    public var stage: Stage
    /// Becomes `AudioRecording.id`, so saving the same file twice never makes two recordings.
    public let recordingID: UUID
    /// nil for files made before names carried it (`Recording-<uuid>.m4a`).
    public let notebookID: UUID?
    /// When the name was made: just before the first sample.
    let namedAt: Date?

    private static let prefix = "Recording-"

    public init(notebookID: UUID, at date: Date = .now, stage: Stage = .finished) {
        self.stage = stage
        recordingID = UUID()
        self.notebookID = notebookID
        namedAt = Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
    }

    /// nil when `name` isn't a recording's.
    public init?(name: String) {
        guard let stage = Stage.allCases.first(where: { name.hasSuffix($0.rawValue) }), name.hasPrefix(Self.prefix),
              name.count > Self.prefix.count + stage.rawValue.count else { return nil }
        self.stage = stage
        let body = name.dropFirst(Self.prefix.count).dropLast(stage.rawValue.count)
        if let id = UUID(uuidString: String(body)) {
            (recordingID, notebookID, namedAt) = (id, nil, nil)
            return
        }
        // Two 36-character UUIDs and digits, joined by dashes.
        let rest = body.dropFirst(36), last = rest.dropFirst(37)
        guard let notebook = UUID(uuidString: String(body.prefix(36))), rest.first == "-",
              let recording = UUID(uuidString: String(rest.dropFirst().prefix(36))), last.first == "-",
              let millis = UInt64(last.dropFirst()), last.dropFirst().first != "+" else { return nil }
        (recordingID, notebookID, namedAt) = (recording, notebook, Date(timeIntervalSince1970: Double(millis) / 1000))
    }

    public var name: String {
        guard let notebookID, let namedAt else { return Self.prefix + recordingID.uuidString + stage.rawValue }
        let millis = UInt64(max(0, (namedAt.timeIntervalSince1970 * 1000).rounded()))
        return "\(Self.prefix)\(notebookID.uuidString)-\(recordingID.uuidString)-\(millis)\(stage.rawValue)"
    }

    /// When the first sample was captured. The recorder puts that moment on the file as its creation date; a copied
    /// or restored file has another date, and then the name's time (a moment too early) has to do.
    public func startedAt(created: Date?) -> Date? {
        guard let namedAt else { return created }
        guard let created, (-1...60).contains(created.timeIntervalSince(namedAt)) else { return namedAt }
        return created
    }
}

public enum RecordingRecovery {
    /// A recording file found in the recordings folder.
    public struct Found: Hashable, Sendable {
        public internal(set) var file: RecordingFile
        public var url: URL
        public var byteCount: Int
        public var created: Date?
        /// Seconds of audio, measured by the App (core has no AVFoundation). nil: the audio can't be read.
        public var duration: TimeInterval?
        /// Where the recording was paused, so its ink stays in step with the audio.
        public internal(set) var pauses: [RecordingPause] = []
        /// Why this file couldn't be turned into an `.m4a` although it has audio (a full disk). The next sweep tries again.
        var problem: String?

        public init(file: RecordingFile, url: URL? = nil, byteCount: Int, created: Date?, duration: TimeInterval? = nil) {
            self.file = file
            self.url = url ?? URL(filePath: file.name)
            self.byteCount = byteCount
            self.created = created
            self.duration = duration
        }

        public var startedAt: Date? { file.startedAt(created: created) }
        /// The duration when there is audio to play.
        public var playable: TimeInterval? { duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
    }

    /// Where a file's notebook is now.
    enum Home: Equatable, Sendable { case notebook(UUID), trashed(title: String), unreadable, gone }

    /// Why a file stays in the recovery list.
    public enum Reason: Hashable, Sendable {
        /// Nothing in it can be played: an `.m4a` of an older version that was cut off, or no audio at all.
        case damaged
        /// Made by a version that didn't note the notebook.
        case notebookUnknown
        /// In Recently Deleted. Not attached: deleting that notebook for good would take the recording along unseen.
        case notebookTrashed(title: String)
        case notebookUnreadable
        case notebookGone
        /// Saving into the notebook failed (a full disk). Tried again at the next sweep.
        case saveFailed(String)

        public var message: String {
            switch self {
            case .damaged: "This recording was cut off and can’t be played. The file is kept."
            case .notebookUnknown: "Margin doesn’t know which notebook this belongs to."
            case .notebookTrashed(let title): "Its notebook “\(title)” is in Recently Deleted. Restore it, or add the recording here."
            case .notebookUnreadable: "Its notebook can’t be read right now."
            case .notebookGone: "Its notebook was deleted."
            case .saveFailed(let why): "It couldn’t be saved into its notebook yet. \(why)"
            }
        }
    }

    enum Decision: Equatable, Sendable {
        case attach(to: UUID)
        case keep(Reason)
        /// Being recorded right now, in this window or another.
        case skipLive
    }

    /// Recording files in `folder`, unmeasured. Other files, folders and empty files (nothing was recorded) are ignored.
    /// Ask for the file being recorded only *after* listing, so one that starts in between is known as live.
    public static func found(in folder: URL) -> [Found] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .creationDateKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        return urls.compactMap { url in
            guard let file = RecordingFile(name: url.lastPathComponent), let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, let bytes = values.fileSize, bytes > 0 else { return nil }
            var found = Found(file: file, url: url, byteCount: bytes, created: values.creationDate)
            found.pauses = pauses(of: file, in: folder)
            return found
        }
    }

    // The pauses of a recording that runs, in a file of their own next to its audio: a crash must not lose them.
    private static func pausesURL(_ file: RecordingFile, in folder: URL) -> URL {
        folder.appending(path: "Pauses-\(file.recordingID.uuidString).json")
    }
    public static func pauses(of file: RecordingFile, in folder: URL) -> [RecordingPause] {
        (try? JSONDecoder().decode([RecordingPause].self, from: Data(contentsOf: pausesURL(file, in: folder)))) ?? []
    }
    public static func savePauses(_ pauses: [RecordingPause], of file: RecordingFile, in folder: URL) throws {
        try JSONEncoder().encode(pauses).write(to: pausesURL(file, in: folder), options: .atomic)
    }
    /// Removes a recording's file that is saved or unwanted, with its pauses.
    public static func remove(_ file: RecordingFile, at url: URL) throws {
        try FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: pausesURL(file, in: url.deletingLastPathComponent()))
    }

    /// Readies the listed files for `recoverRecordings`, off the main actor: `.aac` files become `.m4a`s, all others are
    /// measured. `duration` reads a file with the App's audio framework and throws when it can't.
    public static func prepare(_ listed: [Found], live: Set<String>, duration: (URL) throws -> TimeInterval) -> [Found] {
        var ready: [Found] = []
        // `.aac` first. A crash between the last steps of `finish` leaves both files of one recording: only the `.m4a`
        // that comes out of `finish` counts then, since the other was perhaps never checked.
        for var found in listed.filter({ $0.file.stage == .running }) + listed.filter({ $0.file.stage == .finished }) {
            if !live.contains(found.file.name) {
                switch found.file.stage {
                case .finished: found.duration = try? duration(found.url)
                case .running:
                    do { found = try finish(found, duration: duration) }
                    catch ADTSAudio.Failure.noAudio {}   // stays as it is, listed as damaged
                    catch { found.problem = error.localizedDescription }
                }
            }
            if !ready.contains(where: { $0.file == found.file }) { ready.append(found) }
        }
        return ready
    }

    private static let finishing = NSLock()

    /// Turns the `.aac` of a recording that stopped, or was cut off, into its `.m4a` next to it, and returns that one.
    /// The `.aac` is removed last, once the `.m4a` is complete, on the disk, and `duration` opened it and found all the
    /// audio. On an error, or a crash at any point, the `.aac` is still there and this can run again.
    public static func finish(_ found: Found, duration: (URL) throws -> TimeInterval) throws -> Found {
        guard found.file.stage == .running else { return found }
        return try finishing.withLock {   // two windows can sweep at the same time
            let fm = FileManager.default
            let audio = try ADTSAudio(contentsOf: found.url)
            func check(_ url: URL) throws -> TimeInterval {
                let seconds = try duration(url)
                // A decoder may leave out the encoder's warm-up, a few hundredths of a second.
                guard abs(seconds - audio.duration) < 0.5 else { throw ADTSAudio.Failure.copyUnreadable }
                return seconds
            }
            var done = found
            done.file.stage = .finished
            done.url = found.url.deletingLastPathComponent().appending(path: done.file.name)
            if let seconds = try? check(done.url) {
                done.duration = seconds
            } else {
                let part = done.url.appendingPathExtension("part")   // not a recording's name: never listed
                defer { try? fm.removeItem(at: part) }   // a no-op once moved
                try audio.writeM4A(to: part)
                // AVFoundation tells the format by the extension, so it is checked under its real one. A crash before the
                // check leaves an unchecked `.m4a`, and the `.aac` with it: the next run checks it first.
                if fm.fileExists(atPath: done.url.path) { try fm.removeItem(at: done.url) }
                try fm.moveItem(at: part, to: done.url)
                do { done.duration = try check(done.url) } catch {
                    try? fm.removeItem(at: done.url)
                    throw error
                }
            }
            if let created = found.created { try? fm.setAttributes([.creationDate: created], ofItemAtPath: done.url.path) }
            done.byteCount = (try? done.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? found.byteCount
            try? fm.removeItem(at: found.url)
            return done
        }
    }

    /// Shorter than this is a mistaken tap, not a recording.
    public static let shortest: TimeInterval = 0.5
    /// Nothing worth keeping in the `.aac` of a recording that stopped: no audio yet, or less than `shortest`. False
    /// when it can't be read just now.
    public static func isTooShort(_ url: URL) -> Bool {
        do { return try ADTSAudio(contentsOf: url).duration < shortest } catch ADTSAudio.Failure.noAudio { return true } catch {
            return !FileManager.default.fileExists(atPath: url.path)
        }
    }

    /// What to do with each file, oldest recording first.
    static func plan(_ files: [Found], live: Set<String>, home: (UUID) -> Home) -> [(found: Found, decision: Decision)] {
        func key(_ f: Found) -> (Date, String) { (f.startedAt ?? .distantPast, f.file.name) }
        return files.sorted { key($0) < key($1) }.map { found in
            if live.contains(found.file.name) { return (found, .skipLive) }
            if let problem = found.problem { return (found, .keep(.saveFailed(problem))) }
            // Notebooks keep `.m4a` only: older versions of the app can't play anything else.
            guard found.file.stage == .finished, found.playable != nil else { return (found, .keep(.damaged)) }
            guard let notebookID = found.file.notebookID else { return (found, .keep(.notebookUnknown)) }
            switch home(notebookID) {
            case .notebook(let id): return (found, .attach(to: id))
            case .trashed(let title): return (found, .keep(.notebookTrashed(title: title)))
            case .unreadable: return (found, .keep(.notebookUnreadable))
            case .gone: return (found, .keep(.notebookGone))
            }
        }
    }

    public static func attachedNotice(_ count: Int) -> String {
        count == 1 ? "A recording that wasn’t saved last time was added to this notebook."
            : "\(count) recordings that weren’t saved last time were added to this notebook."
    }

    public static func keptNotice(_ count: Int) -> String {
        count == 1 ? "Margin found a recording that isn’t in a notebook. It’s listed under Recordings."
            : "Margin found \(count) recordings that aren’t in a notebook. They’re listed under Recordings."
    }
}

/// What a sweep did.
public struct RecordingSweep: Sendable {
    public struct Kept: Identifiable, Hashable, Sendable {
        public let found: RecordingRecovery.Found
        public let reason: RecordingRecovery.Reason
        public var id: String { found.file.name }
    }

    /// Recordings that were missing from their notebook until now, oldest first.
    public internal(set) var attached: [(notebookID: UUID, recording: AudioRecording)] = []
    /// The recovery list, oldest first. These files are untouched.
    public internal(set) var kept: [Kept] = []
}

extension LibraryStore {
    /// Puts leftover recordings back into their notebooks. `files` come from `RecordingRecovery.found` with their
    /// durations filled in; `live` are the names of files being recorded now. Safe to run again at any time, and with
    /// a list that another sweep already worked through.
    public func recoverRecordings(_ files: [RecordingRecovery.Found], live: Set<String>) -> RecordingSweep {
        var sweep = RecordingSweep()
        let present = files.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        for (found, decision) in RecordingRecovery.plan(present, live: live, home: { recordingHome($0) }) {
            switch decision {
            case .skipLive: continue
            case .keep(let reason): sweep.kept.append(.init(found: found, reason: reason))
            case .attach(let notebookID):
                do {
                    let known = try hasRecording(found.file.recordingID, in: notebookID)
                    let recording = try attachRecording(found, to: notebookID)
                    if !known { sweep.attached.append((notebookID, recording)) }
                } catch {
                    sweep.kept.append(.init(found: found, reason: .saveFailed(error.localizedDescription)))
                }
            }
        }
        return sweep
    }

    /// Saves one leftover file into `notebookID`, then removes the file. Throws, with the file untouched, when it
    /// can't be saved. Also "Add to This Notebook" in the recovery list.
    @discardableResult
    public func attachRecording(_ found: RecordingRecovery.Found, to notebookID: UUID) throws -> AudioRecording {
        let recording = try addRecording(notebookID: notebookID, fileAt: found.url, startedAt: found.startedAt ?? .now,
                                         duration: found.playable ?? 0, pauses: found.pauses, id: found.file.recordingID)
        // If this fails, the next sweep finds the recording saved and only removes the file.
        try? RecordingRecovery.remove(found.file, at: found.url)
        return recording
    }

    private func recordingHome(_ id: UUID) -> RecordingRecovery.Home {
        if let summary = summaries[id] { return summary.deletedAt == nil ? .notebook(id) : .trashed(title: summary.title) }
        if let copy = recoveredCopies[id], summary(copy) != nil { return .notebook(copy) }
        return unreadableNotebookIDs.contains(id) ? .unreadable : .gone
    }

    /// Saved here before, deleted since or not.
    private func hasRecording(_ id: UUID, in notebookID: UUID) throws -> Bool {
        let items: [RecordingState] = try sidecar(notebookID)
        return items.contains { $0.recording.id == id }
    }
}

extension TabsModel {
    /// The notebooks this window shows: the active document and both split panes, also while Focus Mode shows only one of them. A recording runs for as long as
    /// its notebook is in here (THE-21), however the window is resized, split, swapped or unsplit.
    public func onScreen(active: UUID?) -> Set<UUID> {
        let pair = split ?? splitInFocus
        return Set([active, pair?.leftID, pair?.rightID].compactMap { $0 })
    }
}
