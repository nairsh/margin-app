import Accessibility
import AVFoundation
import MarginCore
import Observation
import Synchronization

/// The one microphone. Recorder work runs on a serial queue, never on the main thread, so ink stays fast.
/// UI tests pass `-MarginFakeRecorder YES`: no microphone, no permission prompt; stopping writes a tone file as
/// long as the time recorded.
final class AudioCapture: @unchecked Sendable {
    static let shared = AudioCapture()
    struct Finished { let file: RecordingFile; let url: URL; let startedAt: Date; let duration: TimeInterval; let pauses: [RecordingPause] }
    enum Failure: LocalizedError {
        case busy, couldNotStart
        var errorDescription: String? {
            switch self {
            case .busy: "Another notebook is already recording. Stop that recording first."
            case .couldNotStart: "Recording couldn't start. Check that a microphone is available."
            }
        }
    }

    static var fake: Bool { TestHooks.current.fakeRecorder }
    private let queue = DispatchQueue(label: "com.nairsh.margin.audio", qos: .userInitiated)
    /// The running recording. The fake one has no recorder.
    private struct Capture {
        let file: RecordingFile
        let url: URL
        let startedAt: Date
        var recorder: AVAudioRecorder? = nil
        var end: RecorderEnd? = nil   // the recorder's delegate is weak
        var pauses: [RecordingPause] = []
        /// Seconds into the audio where it stands still now; nil while it records.
        var pausedAt: TimeInterval? = nil
        /// Seconds since the start, without the finished pauses.
        func recorded(at date: Date) -> TimeInterval { date.timeIntervalSince(startedAt) - pauses.reduce(0) { $0 + $1.length } }
    }
    /// Only touched on `queue`.
    private var capture: Capture? { didSet { recordingNow.withLock { $0 = capture != nil } } }
    private let recordingNow = Mutex(false)

    /// True while any notebook is recording (there is one microphone). Never waits; a recording that is just starting
    /// doesn't count yet (`preparePlayback` does wait for it).
    var isRecording: Bool { recordingNow.withLock { $0 } }

    /// Where recordings are written while they run. Not the temporary folder: iOS can empty that, and a recording
    /// that couldn't be saved into its notebook yet must survive until saving is retried (`RecordingRecoveryModel`).
    /// A UI-test library has its own, so what one test leaves behind can't show up in the next.
    @MainActor static func folder(for library: LibraryStore) -> URL {
        TestHooks.current.reset ? library.rootURL.appending(path: "Recordings", directoryHint: .isDirectory)
            : URL.applicationSupportDirectory.appending(path: "Margin Recordings", directoryHint: .isDirectory)
    }

    /// The file being recorded in any window, by name. Waits for a recording that is just starting, off the main thread.
    func liveFiles() async -> Set<String> {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: Set([self.capture?.url.lastPathComponent].compactMap { $0 })) }
        }
    }

    /// Calls back on the main queue when a recording is on but its recorder has ended by itself.
    func ifRecorderEnded(_ then: @escaping @MainActor @Sendable () -> Void) {
        queue.async {
            guard let capture = self.capture, capture.pausedAt == nil, let recorder = capture.recorder, !recorder.isRecording else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated(then) }
        }
    }

    /// Pauses the recording, or goes on in the same file. Returns the pauses so far; nil when nothing is recording or it
    /// couldn't go on.
    func setPaused(_ paused: Bool) async -> [RecordingPause]? {
        await withCheckedContinuation { done in queue.async { done.resume(returning: self.setPausedOnQueue(paused)) } }
    }

    private func setPausedOnQueue(_ paused: Bool) -> [RecordingPause]? {
        guard var capture else { return nil }
        if paused, capture.pausedAt == nil {
            capture.pausedAt = capture.recorder?.currentTime ?? capture.recorded(at: .now)
            capture.recorder?.pause()
        } else if !paused, let at = capture.pausedAt {
            if let recorder = capture.recorder, !recorder.record() { return nil }
            // Measured on the clock of the ink, so what is written next lies at the right place in the audio.
            capture.pauses.append(RecordingPause(at: at, length: max(0, capture.recorded(at: .now) - at)))
            capture.pausedAt = nil
            // Beside the audio, for a sweep after a crash. Without it the recording is still whole, only its ink is out of step.
            try? RecordingRecovery.savePauses(capture.pauses, of: capture.file, in: capture.url.deletingLastPathComponent())
        }
        self.capture = capture
        return capture.pauses
    }

    /// How loud it is now, 0...1. The fake recorder hears the same sound all the time.
    func level() async -> Double {
        await withCheckedContinuation { done in
            queue.async {
                guard let capture = self.capture, capture.pausedAt == nil else { return done.resume(returning: 0) }
                guard let recorder = capture.recorder else { return done.resume(returning: 0.6) }
                recorder.updateMeters()
                // Speech is about -40 to -10 dB.
                done.resume(returning: min(1, max(0, (Double(recorder.averagePower(forChannel: 0)) + 50) / 45)))
            }
        }
    }

    static func requestPermission() async -> Bool {
        if fake { return true }
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    /// Returns when the first sample is captured, on the `Date()` clock that stamps `Stroke.startedAt`.
    /// The file's name says which notebook it belongs to, so a later launch can still save it there.
    /// `ended`: the recorder finished, by `stop` or by itself (a full disk).
    func start(notebookID: UUID, in folder: URL, ended: @escaping @MainActor (RecordingFile) -> Void) async throws -> (file: RecordingFile, startedAt: Date) {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result { try self.startOnQueue(notebookID, folder, ended) }) }
        }
    }

    private func startOnQueue(_ notebookID: UUID, _ folder: URL, _ ended: @escaping @MainActor (RecordingFile) -> Void) throws -> (file: RecordingFile, startedAt: Date) {
        guard capture == nil else { throw Failure.busy }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // `.aac` (ADTS; AVAudioRecorder and AVAudioFile pick the format by the extension): readable up to the last frame
        // if the app dies now. An .m4a isn't, until it is closed. `stop` turns it into the .m4a that is saved.
        let file = RecordingFile(notebookID: notebookID, stage: .running)
        let url = folder.appending(path: file.name)
        if Self.fake {
            // Something to recover if the test kills the app now; stopping writes the real length over it.
            try Self.writeTone(to: url, seconds: 1)
            let now = Date()
            capture = Capture(file: file, url: url, startedAt: now)
            return (file, now)
        }
        var started = false
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        defer { if !started { try? session.setActive(false, options: .notifyOthersOnDeactivation) } }
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true)
        #endif
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ])
        defer { if !started { recorder.deleteRecording() } }   // nothing was captured: leave no empty file behind
        recorder.isMeteringEnabled = true   // the bar shows that the microphone hears something
        guard recorder.prepareToRecord() else { throw Failure.couldNotStart }
        // Drift contract (docs/study-ai.md): read the recorder's device clock and Date() back to back, then start
        // capture at a known device time, so startedAt is the first sample's time, not the button press.
        let lead: TimeInterval = 0.05
        let device = recorder.deviceCurrentTime, wall = Date()
        guard recorder.record(atTime: device + lead) else { throw Failure.couldNotStart }
        started = true
        let end = RecorderEnd { Task { @MainActor in ended(file) } }
        recorder.delegate = end
        let start = wall.addingTimeInterval(lead)
        capture = Capture(file: file, url: url, startedAt: start, recorder: recorder, end: end)
        // For a sweep after a crash (`RecordingFile.startedAt`): the ink stays in step with the audio.
        try? FileManager.default.setAttributes([.creationDate: start], ofItemAtPath: url.path)
        return (file, start)
    }

    /// Synchronous so quitting the app can still save. nil when nothing was recording, or when it was stopped before
    /// half a second of audio was captured (capture starts 0.05 s after the tap); that file is deleted.
    /// Turning the .aac into an .m4a copies it (about 30 MB an hour), without encoding again. If that fails (a full
    /// disk), the .aac stays and the next sweep tries again.
    /// `interrupted`: iOS has already switched the session off. Doing it again here could make iOS forget that this app
    /// was interrupted, and then it doesn't say when the interruption is over.
    func stop(interrupted: Bool = false) throws -> Finished? {
        try queue.sync {
            guard let capture else { return nil }
            defer { self.capture = nil }
            let url = capture.url, startedAt = capture.startedAt
            if let recorder = capture.recorder {
                recorder.stop()
                #if os(iOS)
                if !interrupted { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
                #endif
            } else {
                // ponytail: the fake caps a test recording at 10 minutes.
                try Self.writeTone(to: url, seconds: min(600, max(1, capture.pausedAt ?? capture.recorded(at: .now))))
            }
            // Duration from the saved file, not a timer.
            let done: RecordingRecovery.Found
            do {
                done = try RecordingRecovery.finish(.init(file: capture.file, url: url, byteCount: 0, created: startedAt), duration: Self.duration(of:))
            } catch {
                // Stopped right after the tap: nothing to keep. Otherwise the file stays for the user.
                guard Date().timeIntervalSince(startedAt) < 1, RecordingRecovery.isTooShort(url) else { throw error }
                try? RecordingRecovery.remove(capture.file, at: url)
                return nil
            }
            let duration = done.duration ?? 0
            if duration < RecordingRecovery.shortest { try? RecordingRecovery.remove(done.file, at: done.url); return nil }
            return Finished(file: done.file, url: done.url, startedAt: startedAt, duration: duration, pauses: capture.pauses)
        }
    }

    /// The notebook that was recording is gone without a stop (its last window went away in a way the app didn't
    /// see): end the capture, so it neither runs on unseen nor blocks the next one. The .aac stays in the
    /// folder and the next sweep saves it.
    func abandon(_ abandoned: RecordingFile) {
        queue.async {
            guard self.capture?.file == abandoned else { return }
            self.capture?.recorder?.stop()
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
            self.capture = nil
        }
    }

    /// Seconds of audio in a file. Throws when it can't be read, like an .m4a cut off by a crash.
    static func duration(of url: URL) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.fileFormat.sampleRate
    }

    /// Before play(), or the first play can be silent. iOS: play through the speaker even with the silent switch on.
    /// Not on the main thread, because waking the audio system can take a while. False while any notebook is recording
    /// (there is one microphone).
    func preparePlayback() async -> Bool {
        await withCheckedContinuation { done in
            queue.async {
                guard self.capture == nil else { return done.resume(returning: false) }
                #if os(iOS)
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                try? AVAudioSession.sharedInstance().setActive(true)
                #endif
                done.resume(returning: true)
            }
        }
    }

    /// Silence of the given length, AAC in .m4a or .aac (by the extension), so test runs make no sound. Fixtures and the
    /// fake recorder only.
    /// Writes 1 s at a time with one buffer.
    static func writeTone(to url: URL, seconds: TimeInterval) throws {
        let rate = 22_050.0
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1],
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate)) else { throw Failure.couldNotStart }
        buffer.floatChannelData![0].update(repeating: 0, count: Int(rate))
        var remaining = Int(seconds * rate)
        while remaining > 0 {
            let count = min(remaining, Int(rate))
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
            remaining -= count
        }
        file.close()   // finishes the file before anyone reads it
    }
}

private final class RecorderEnd: NSObject, AVAudioRecorderDelegate {
    private let ended: @Sendable () -> Void
    init(_ ended: @escaping @Sendable () -> Void) { self.ended = ended }
    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) { ended() }
    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) { ended() }
}

/// Notification observers that end with their owner.
private final class ObserverTokens {
    var all: [any NSObjectProtocol] = []
    deinit { for token in all { NotificationCenter.default.removeObserver(token) } }
}

/// Recording and playback for one open notebook. Owned by `EditorState`.
@MainActor @Observable
final class AudioController {
    let library: LibraryStore
    let document: NotebookDocument
    private(set) var recordings: [AudioRecording] = []
    /// Recordings whose audio hasn't downloaded yet (synced from another device).
    private(set) var waiting: Set<UUID> = []
    /// Asked to play while waiting: plays as soon as its audio arrives (`reload` runs after every sync merge).
    @ObservationIgnored private var playWhenDownloaded: UUID?
    /// Set while this notebook is recording.
    private(set) var recordingSince: Date? { didSet { pausedAt = nil; pausedTime = 0 } }
    /// When the running recording was paused; nil while it records.
    private(set) var pausedAt: Date?
    /// Seconds of the pauses that are over.
    private(set) var pausedTime: TimeInterval = 0
    @ObservationIgnored private var switchingPause = false
    var micDenied = false
    var showList = false
    /// Record once the list has closed: an alert ("Microphone is off") can't open while a sheet is closing.
    @ObservationIgnored var recordsAfterList = false
    // Player
    private(set) var current: AudioRecording?
    private(set) var isPlaying = false
    private(set) var time: TimeInterval = 0
    private(set) var rate: Float = 1
    /// Off = follow mode: the page shows only ink written before the playback position.
    var showAllInk = false
    private(set) var moments: [StrokeMoment] = []
    /// Follow the page: the page being written at the playback position (`AudioSync.writingPage`), nil before the
    /// first stroke or with the player closed. Changes only when the writing moves to another page, so the editor
    /// can watch it without redrawing on every tick.
    private(set) var followPageID: UUID?
    @ObservationIgnored private var visits: [PageVisit] = []
    @ObservationIgnored var report: (String) -> Void = { _ in }
    /// A calm message (not an error), shown as the editor's notice.
    @ObservationIgnored var notify: (String) -> Void = { _ in }
    /// Set with `recordingSince`: the file being recorded. Not observed, so `deinit` can read it.
    @ObservationIgnored private var recordingFile: RecordingFile?
    /// Stopped recordings that couldn't be saved into the notebook yet. Their files stay in `AudioCapture.folder`;
    /// saving is tried again on the next stop or play, and by the sweep at the next launch.
    @ObservationIgnored private var unsaved: [AudioCapture.Finished] = []
    #if os(iOS)
    @ObservationIgnored private var observers: ObserverTokens?
    /// Something took the microphone, until recording goes on or the user stops, plays or leaves: when it began, and
    /// whether by closing the cover, since iOS gives no advice to go on when that opens again.
    @ObservationIgnored private var interrupted: (since: Date, byCover: Bool)?
    /// After this the lecture is probably over, and a microphone that switches itself on would be a surprise.
    private static let resumeLimit: TimeInterval = 10 * 60
    #endif
    @ObservationIgnored private var player: AVAudioPlayer?
    /// Getting the player for `current` ready. Until then `isPlaying` says whether it plays once it is.
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var starting = false
    /// Stop was asked for while the recorder was still starting (closing the notebook right after tapping record).
    @ObservationIgnored private var stopWhenStarted = false

    init(library: LibraryStore, document: NotebookDocument) {
        self.library = library
        self.document = document
        reload()
        RecordingRecoveryModel.shared.opened(self)
    }

    deinit { if let recordingFile { AudioCapture.shared.abandon(recordingFile) } }

    func reload() {
        do { recordings = try library.recordings(in: document.notebook.id) }
        catch { recordings = []; report("Recordings couldn't be loaded. \(error.localizedDescription)") }
        waiting = Set(recordings.filter { !library.isDownloaded($0, in: document.notebook.id) }.map(\.id))
        if let id = playWhenDownloaded, !waiting.contains(id), let recording = recordings.first(where: { $0.id == id }) {
            playWhenDownloaded = nil
            open(recording)
        }
    }

    /// A recording (also one that is starting, or that couldn't be saved yet) or a player, also one waiting for its download.
    var isInUse: Bool { recordingSince != nil || starting || !unsaved.isEmpty || current != nil || playWhenDownloaded != nil }

    // MARK: Recording

    /// The record buttons: starts or stops, and says so to VoiceOver.
    func toggleRecording() {
        guard recordingSince == nil else {
            stopRecording()
            AccessibilityNotification.Announcement("Recording stopped").post()
            return
        }
        recordAndAnnounce()
    }

    func recordAndAnnounce() {
        Task {
            await record()
            if recordingSince != nil { AccessibilityNotification.Announcement("Recording started").post() }
        }
    }

    func record() async {
        guard recordingSince == nil, !starting else { return }
        starting = true
        stopWhenStarted = false
        playWhenDownloaded = nil   // or its arrival would end this recording and play aloud
        defer { starting = false }
        guard await AudioCapture.requestPermission() else { micDenied = true; return }
        guard !stopWhenStarted else { return }
        closePlayer()
        observeAudioSystem()
        do {
            let started = try await AudioCapture.shared.start(notebookID: document.notebook.id, in: AudioCapture.folder(for: library)) { [weak self] in
                self?.recorderEnded($0)
            }
            recordingFile = started.file
            recordingSince = started.startedAt
            #if DEBUG && os(iOS)
            if TestHooks.current.interruptRecording, !Self.interruptedForTest { Self.interruptedForTest = true; Self.interruptForTest() }
            #endif
        } catch { report(error.localizedDescription); return }
        if stopWhenStarted { stopRecording() }
    }

    func togglePause() {
        guard let since = recordingSince, !switchingPause else { return }
        switchingPause = true
        let pausing = pausedAt == nil
        Task {
            defer { switchingPause = false }
            let pauses = await AudioCapture.shared.setPaused(pausing)
            guard recordingSince == since else { return }   // stopped meanwhile
            guard let pauses else {
                if stopRecording() { notify("Recording couldn't go on, perhaps because something else uses the microphone. What was recorded is saved.") }
                return
            }
            pausedTime = pauses.reduce(0) { $0 + $1.length }
            pausedAt = pausing ? .now : nil
            AccessibilityNotification.Announcement(pausing ? "Recording paused" : "Recording resumed").post()
        }
    }

    /// Seconds recorded, without the pauses.
    func recordedTime(at date: Date) -> TimeInterval {
        guard let recordingSince else { return 0 }
        return (pausedAt ?? date).timeIntervalSince(recordingSince) - pausedTime
    }

    /// The recorder stopped by itself. Without this the bar would go on counting with nothing being recorded.
    private func recorderEnded(_ file: RecordingFile) {
        guard recordingSince != nil, recordingFile == file, stopRecording() else { return }
        notify("Recording stopped by itself, perhaps because the storage is full or the microphone went away. What was recorded until then is saved.")
    }

    /// Stops and saves. Synchronous so closing and quitting save. False only when the recording
    /// stopped by this call couldn't be saved: the caller then stays put once, so the user sees why. The file is kept
    /// and retried quietly on later stops and plays, which never block on it again (an error that never clears,
    /// such as a deck from a newer app version, must not lock the user in).
    @discardableResult func stopRecording(interrupted: Bool = false) -> Bool {
        if starting { stopWhenStarted = true }
        #if os(iOS)
        // Behind a locked screen only the recording keeps the app running, and it ends before it is saved.
        let time = recordingSince == nil ? nil : BackgroundTime("Save recording")
        defer { time?.end() }
        if !interrupted { self.interrupted = nil }
        #endif
        var stopped: AudioCapture.Finished?
        if recordingSince != nil {
            recordingSince = nil
            recordingFile = nil
            do { stopped = try AudioCapture.shared.stop(interrupted: interrupted) }
            catch { report("The recording couldn't be saved. Margin keeps its file, listed under Recordings. \(error.localizedDescription)"); return false }
        }
        guard stopped != nil || !unsaved.isEmpty else { return true }
        defer { reload() }
        unsaved.removeAll { save($0) }
        guard let stopped else { return true }
        do { try saveOrThrow(stopped) } catch {
            unsaved.append(stopped)
            report("The recording couldn't be saved yet. Margin keeps it and tries again when you stop or play a recording. \(error.localizedDescription)")
            return false
        }
        return true
    }

    private func save(_ done: AudioCapture.Finished) -> Bool { (try? saveOrThrow(done)) != nil }
    private func saveOrThrow(_ done: AudioCapture.Finished) throws {
        // A notebook purged by sync while recording: the audio goes to its recovered copy instead.
        let title = document.notebook.title
        let saved = try library.saveRecording(notebookID: document.notebook.id, fileAt: done.url, startedAt: done.startedAt,
                                              duration: done.duration, pauses: done.pauses, title: title, id: done.file.recordingID)
        try? RecordingRecovery.remove(done.file, at: done.url)
        if saved.recovered { notify("This notebook was deleted on another device. Your recording was kept in “\(title) (Recovered)”.") }
    }

    /// iOS: things that end a recording. Stop and save it, and say why, so the red bar never runs on without sound.
    private func observeAudioSystem() {
        #if os(iOS)
        guard observers == nil else { return }
        let tokens = ObserverTokens()
        func on(_ name: Notification.Name, _ handle: @escaping @Sendable (Notification) -> Void) {
            tokens.all.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: handle))
        }
        // A call, Siri, another app or a closed cover takes the microphone, or gives it back.
        on(AVAudioSession.interruptionNotification) { [weak self] note in
            func value(_ key: String) -> UInt { note.userInfo?[key] as? UInt ?? 0 }
            let began = value(AVAudioSessionInterruptionTypeKey) == AVAudioSession.InterruptionType.began.rawValue
            let reason = AVAudioSession.InterruptionReason(rawValue: value(AVAudioSessionInterruptionReasonKey))
            let resume = AVAudioSession.InterruptionOptions(rawValue: value(AVAudioSessionInterruptionOptionKey)).contains(.shouldResume)
            MainActor.assumeIsolated { if began { self?.interruptionBegan(reason) } else { self?.interruptionEnded(shouldResume: resume) } }
        }
        // The system's audio service crashed and restarted: every recorder and player made before is dead.
        on(AVAudioSession.mediaServicesWereResetNotification) { [weak self] _ in
            MainActor.assumeIsolated { self?.audioWasReset() }
        }
        // Headphones or a microphone came or went.
        on(AVAudioSession.routeChangeNotification) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            let before = (note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)?.inputs.map(\.uid) ?? []
            let now = AVAudioSession.sharedInstance().currentRoute.inputs.map(\.uid)
            let lostMicrophone = !Set(before).isSubset(of: now)
            MainActor.assumeIsolated { self?.routeChanged(reason, lostMicrophone: lostMicrophone) }
        }
        observers = tokens
        #if DEBUG
        if AudioCapture.fake { AudioResetTest.listen }
        #endif
        #endif
    }

    #if os(iOS)
    private func endRecording(_ why: String) {
        guard recordingSince != nil, stopRecording() else { return }
        notify("Recording stopped because \(why). It was saved.")
    }

    /// What was recorded is saved, and when iOS says the microphone is free, a second recording starts by itself: in a
    /// lecture nobody may be looking at the screen. Not the same recording: its clock must run without gaps to stay in
    /// step with the ink.
    private func interruptionBegan(_ reason: AVAudioSession.InterruptionReason?) {
        guard recordingSince != nil else { return }
        if reason == .routeDisconnected { return endRecording("the microphone was disconnected") }
        // A paused one doesn't start again by itself.
        guard pausedAt == nil else {
            if stopRecording(interrupted: true) { notify("Something else, like a phone call, needs the microphone. Your paused recording is saved.") }
            return
        }
        interrupted = (.now, reason == .builtInMicMuted)
        if stopRecording(interrupted: true) {
            notify("Something else, like a phone call, needs the microphone. The recording until now is saved, and a new one starts when the microphone is free.")
        }
    }

    private func interruptionEnded(shouldResume: Bool) {
        guard recordingSince == nil, let interrupted else { return }
        self.interrupted = nil
        guard shouldResume || interrupted.byCover, !AudioCapture.shared.isRecording, -interrupted.since.timeIntervalSinceNow < Self.resumeLimit else {
            notify("Recording stopped because something else, like a phone call, needed the microphone. It was saved.")
            return
        }
        let time = BackgroundTime("Resume recording")
        Task {
            await record()
            if recordingSince != nil {
                notify("Something else, like a phone call, needed the microphone for a while. The recording before it is saved, and a new one is running.")
            }
            time.end()
        }
    }

    #if DEBUG
    private static var interruptedForTest = false
    private static func interruptForTest() {
        Task {
            for (type, options) in [(AVAudioSession.InterruptionType.began, AVAudioSession.InterruptionOptions()), (.ended, .shouldResume)] {
                try? await Task.sleep(for: .seconds(1))
                NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
                    AVAudioSessionInterruptionTypeKey: type.rawValue, AVAudioSessionInterruptionOptionKey: options.rawValue])
            }
        }
    }
    #endif

    private func audioWasReset() {
        endRecording("the audio system restarted")
        // The player is dead too. It stays open at its place, and the next Play makes a new one (`resume`). Not now:
        // another notebook's recording may not have heard of the restart yet, and still count as running.
        opening?.cancel()
        opening = nil
        ticker?.cancel()
        player = nil
        isPlaying = false
    }

    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason?, lostMicrophone: Bool) {
        guard reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
        if reason == .oldDeviceUnavailable {
            // Unplugged headphones: don't go on through the speaker for the whole room to hear.
            if isPlaying { pause() }
            // Headphones without a microphone don't matter to a recording.
            if lostMicrophone { return endRecording("the microphone was disconnected") }
        }
        guard recordingSince != nil else { return }
        AudioCapture.shared.ifRecorderEnded { [weak self] in self?.endRecording("the audio device changed") }
    }
    #endif

    func delete(_ recording: AudioRecording) {
        if current?.id == recording.id { closePlayer() }
        do { try library.deleteRecording(recording.id, in: document.notebook.id) } catch { report(error.localizedDescription) }
        reload()
    }

    func rename(_ recording: AudioRecording, to title: String) {
        do { try library.renameRecording(recording.id, in: document.notebook.id, to: title) } catch { report(error.localizedDescription) }
        reload()
        if let current, let renamed = recordings.first(where: { $0.id == current.id }) { self.current = renamed }
    }

    /// The numbers of the pages written on during each recording. A page at a time: a notebook can have hundreds.
    func pagesWritten() async -> [UUID: [Int]] {
        var found: [UUID: [Int]] = [:]
        guard let oldest = recordings.map(\.startedAt).min() else { return found }
        for (index, page) in document.notebook.pages.enumerated() where page.modifiedAt >= oldest {
            guard !Task.isCancelled else { return found }
            guard let content = try? await document.loadContentForThumbnail(for: page.id) else { continue }   // not kept in memory
            let recordings = recordings
            let written = await Task.detached(priority: .utility) { recordings.filter { AudioSync.isWritten(content, during: $0) }.map(\.id) }.value
            for id in written { found[id, default: []].append(index + 1) }
        }
        return found
    }

    // MARK: Playback

    func skip(_ seconds: TimeInterval) { seek(to: time + seconds) }

    func open(_ recording: AudioRecording, at start: TimeInterval = 0, play: Bool = true) {
        // Playing would block writing and play into the microphone: finish the recording first.
        guard stopRecording() else { return }
        if !starting && AudioCapture.shared.isRecording { return reportBusy() }
        if waiting.contains(recording.id) {
            playWhenDownloaded = recording.id
            notify("This recording is still downloading. It plays when it arrives.")
            return
        }
        if current?.id != recording.id || (play && !isPlaying) {
            closePlayer()
            observeAudioSystem()
            current = recording
            prepare(recording)
            loadMoments(recording)
        }
        seek(to: start)
        if play { resume() }
    }

    private func reportBusy() { report("Another notebook is recording. Stop that recording first.") }

    private func prepare(_ recording: AudioRecording) {
        let wasStarting = starting
        opening = Task { [weak self] in
            let ready = await AudioCapture.shared.preparePlayback()
            guard let self, !Task.isCancelled else { return }
            opening = nil
            guard ready || wasStarting else {
                closePlayer()
                reportBusy()
                return
            }
            startPlayer(recording)
        }
    }

    private func startPlayer(_ recording: AudioRecording) {
        do {
            // Asset files have no extension; say what they are.
            let player = try AVAudioPlayer(contentsOf: document.assetURL(recording.assetID), fileTypeHint: AVFileType.m4a.rawValue)
            player.enableRate = true
            player.prepareToPlay()
            player.rate = rate
            player.currentTime = time
            self.player = player
        } catch {
            closePlayer()
            report("This recording can't be played. \(error.localizedDescription)")
            return
        }
        if isPlaying { resume() }
    }

    func resume() {
        guard let current else { return }
        if player == nil, opening == nil {   // lost when the audio system restarted
            if AudioCapture.shared.isRecording { return reportBusy() }
            prepare(current)
        }
        if time >= current.duration - 0.05 { seek(to: 0) }
        isPlaying = true
        guard let player else { return }   // still opening: `startPlayer` calls this again
        player.play()
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, let player = self.player, let current = self.current else { return }
                if player.isPlaying { self.setTime(player.currentTime) }
                else {
                    // AVAudioPlayer rewinds to 0 when it finishes: show the end. A system pause (a call) keeps its place.
                    // A player the audio system lost also says 0: then the last place known is right.
                    self.isPlaying = false
                    let ended = self.time > current.duration - 2
                    self.setTime(player.currentTime > 0 ? player.currentTime : ended ? current.duration : self.time)
                    return
                }
            }
        }
    }

    func pause() {
        player?.pause()
        ticker?.cancel()
        isPlaying = false
        if let player { setTime(player.currentTime) }
    }

    func seek(to value: TimeInterval) {
        let t = min(max(0, value), current?.duration ?? 0)
        player?.currentTime = t
        setTime(t)
    }

    /// Every change of the playback position goes through here, so `followPageID` keeps up.
    private func setTime(_ value: TimeInterval) {
        time = value
        updateFollowPage()
    }

    private func updateFollowPage() {
        let page: UUID? = current == nil ? nil : AudioSync.writingPage(at: time, in: visits)
        // Assign only on a change: observers (the editor) wake only when the page being written changes.
        if page != followPageID { followPageID = page }
    }

    func cycleRate() {
        rate = PlaybackSpeed.next(after: rate)
        player?.rate = rate
    }

    /// Tap on ink: jump to when it was written, switching recordings if needed.
    func jump(to moment: StrokeMoment) {
        guard let recording = recordings.first(where: { $0.id == moment.position.recordingID }) else { return }
        open(recording, at: moment.position.time, play: isPlaying)
    }

    func closePlayer() {
        opening?.cancel()
        opening = nil
        ticker?.cancel()
        player?.stop()
        player = nil
        current = nil
        isPlaying = false
        time = 0
        moments = []
        visits = []
        updateFollowPage()
    }

    /// Follow mode for one page: the strokes to draw, or nil to draw everything.
    func followIDs(_ content: PageContent?) -> Set<UUID>? {
        guard let content, let current, !showAllInk else { return nil }
        return AudioSync.visibleStrokeIDs(in: content, at: time, in: current)
    }

    private func loadMoments(_ recording: AudioRecording) {
        // Only pages changed since the recording began can hold ink written during it.
        let pages = document.notebook.pages.filter { $0.modifiedAt >= recording.startedAt }.map(\.id)
        let document = document
        Task { [weak self] in
            var contents: [PageContent] = []
            for id in pages { if let c = try? await document.loadContentForThumbnail(for: id) { contents.append(c) } }
            guard let self, self.current?.id == recording.id else { return }
            self.moments = AudioSync.keyMoments(in: contents, recording: recording)
            self.visits = AudioSync.pageVisits(in: contents, recording: recording)
            self.updateFollowPage()
        }
    }
}
