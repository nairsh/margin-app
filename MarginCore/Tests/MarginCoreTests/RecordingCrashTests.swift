import Foundation
import Testing
@testable import MarginCore
#if canImport(AVFoundation)
import AVFoundation
#endif

// THE-12: a recording that was still being written when the app died. It runs as .aac (ADTS), which survives that, and
// becomes the .m4a notebooks keep.

private let start = Date(timeIntervalSince1970: 1_790_000_000)

/// One ADTS frame at 44.1 kHz, mono, as AVAudioRecorder writes them (`ff f9 50`), around `payload`.
private func adts(_ payload: [UInt8]) -> Data {
    let n = payload.count + 7
    let high = UInt8(n >> 11), middle = UInt8((n >> 3) & 0xFF), low = UInt8(n & 7)
    let header: [UInt8] = [0xFF, 0xF9, 0x50, 0x40 | high, middle, (low << 5) | 0x1F, 0xFC]
    return Data(header + payload)
}

/// `count` frames of different lengths and contents. Real frames never look like a frame header inside.
private func payloads(_ count: Int) -> [[UInt8]] {
    var all: [[UInt8]] = []
    for i in 0..<count {
        let length = 20 + (i * 37) % 400
        var bytes: [UInt8] = []
        for k in 0..<length { bytes.append(UInt8((i * 31 + k) % 251)) }
        all.append(bytes)
    }
    return all
}
private func seconds(_ frames: Int) -> TimeInterval { Double(frames) * 1024 / 44_100 }

/// Reads an .m4a the way a player does: the boxes, then every frame through the chunk and size tables.
private struct M4A {
    let bytes: [UInt8]
    init(_ url: URL) throws { bytes = [UInt8](try Data(contentsOf: url)) }

    func u32(_ at: Int) -> Int {
        var value = 0
        for byte in bytes[at..<at + 4] { value = (value << 8) | Int(byte) }
        return value
    }
    /// The contents of the box at `path`, e.g. "moov/trak/mdia/mdhd".
    func box(_ path: String) -> Range<Int>? {
        var range = 0..<bytes.count
        for name in path.split(separator: "/") {
            var at = range.lowerBound, hit: Range<Int>?
            while at + 8 <= range.upperBound {
                let size = u32(at)
                guard size >= 8, at + size <= range.upperBound else { return nil }
                if bytes[at + 4..<at + 8].elementsEqual(name.utf8) { hit = at + 8..<at + size; break }
                at += size
            }
            guard let hit else { return nil }
            range = hit
        }
        return range
    }
    var duration: TimeInterval? { box("moov/trak/mdia/mdhd").map { Double(u32($0.lowerBound + 16)) / Double(u32($0.lowerBound + 12)) } }
    func frames() throws -> [[UInt8]] {
        let table = "moov/trak/mdia/minf/stbl/"
        let sizes = try #require(box(table + "stsz")).lowerBound, offsets = try #require(box(table + "stco")).lowerBound
        let runs = try #require(box(table + "stsc")).lowerBound, audio = try #require(box("mdat"))
        var frames: [[UInt8]] = [], run = 0
        for chunk in 0..<u32(offsets + 4) {
            while run + 1 < u32(runs + 4), u32(runs + 8 + (run + 1) * 12) <= chunk + 1 { run += 1 }
            var at = u32(offsets + 8 + chunk * 4)
            for _ in 0..<u32(runs + 8 + run * 12 + 4) {
                let size = u32(sizes + 12 + frames.count * 4)
                #expect(at >= audio.lowerBound && at + size <= audio.upperBound)
                frames.append(Array(bytes[at..<at + size]))
                at += size
            }
        }
        #expect(frames.count == u32(sizes + 8))
        return frames
    }
}

private struct Unreadable: Error {}
/// Stands in for AVAudioFile: opens finished .m4a files only.
private func m4aDuration(_ url: URL) throws -> TimeInterval {
    guard url.pathExtension == "m4a", let seconds = try M4A(url).duration else { throw Unreadable() }
    return seconds
}

private struct Folder {
    let url = testTempURL("MarginCrashTests")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }

    /// What a killed app leaves: `frames` complete frames and, unless 0, the first `cut` bytes of another.
    func leave(_ notebookID: UUID = UUID(), frames: [[UInt8]], cut: Int = 0) throws -> RecordingFile {
        let file = RecordingFile(notebookID: notebookID, at: start, stage: .running)
        let audio = frames.reduce(into: Data()) { $0 += adts($1) } + adts([UInt8](repeating: 7, count: 300)).prefix(cut)
        try audio.write(to: url.appending(path: file.name))
        return file
    }
    func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }
    func prepared(live: Set<String> = [], _ duration: (URL) throws -> TimeInterval = m4aDuration) -> [RecordingRecovery.Found] {
        RecordingRecovery.prepare(RecordingRecovery.found(in: url), live: live, duration: duration)
    }
}

private func finished(_ file: RecordingFile) -> RecordingFile { var f = file; f.stage = .finished; return f }

@Test func aRunningRecordingHasItsOwnFileName() throws {
    let file = RecordingFile(notebookID: UUID(), at: start, stage: .running)
    #expect(file.name.hasSuffix(".aac"))
    #expect(RecordingFile(name: file.name) == file)
    let done = finished(file)
    #expect(done.name.hasSuffix(".m4a") && done.name.dropLast(4) == file.name.dropLast(4), "the same notebook, recording and time")
    #expect(RecordingFile(name: done.name + ".part") == nil, "a copy being written is never taken for a recording")
}

@Test func aCutOffRecordingKeepsEveryCompleteFrame() throws {
    let folder = try Folder()
    // Cut in the header, just after it, and one byte before the end; more and fewer frames than a chunk holds.
    for (count, cut) in [(1, 0), (43, 3), (100, 8), (300, 306)] {
        let frames = payloads(count), file = try folder.leave(frames: frames, cut: cut)
        let found = try #require(folder.prepared().first)
        #expect(found.file == finished(file))
        #expect(abs(try #require(found.playable) - seconds(count)) < 0.001)
        #expect(try M4A(found.url).frames() == frames, "the same audio, nothing encoded again")
        #expect(found.byteCount == (try Data(contentsOf: found.url)).count)
        #expect(try folder.names() == [finished(file).name], "the .aac goes once the .m4a is complete")
        try FileManager.default.removeItem(at: found.url)
    }
}

@Test func damageInTheMiddleCostsOnlyTheDamagedPart() throws {
    let folder = try Folder()
    let frames = payloads(20), file = RecordingFile(notebookID: UUID(), stage: .running)
    // Zeros where a power cut lost a block, in the middle and at the end.
    let audio = frames[..<10].reduce(into: Data()) { $0 += adts($1) } + Data(count: 4096)
        + frames[10...].reduce(into: Data()) { $0 += adts($1) } + Data(count: 4096)
    try audio.write(to: folder.url.appending(path: file.name))
    #expect(try M4A(try #require(folder.prepared().first).url).frames() == frames)
}

@Test func theOriginalStaysUntilItsCopyIsCheckedAndIsTriedAgain() throws {
    let folder = try Folder()
    let file = try folder.leave(frames: payloads(200), cut: 50)
    let before = try Data(contentsOf: folder.url.appending(path: file.name))
    let home = UUID()
    // The copy can't be opened, or it is shorter than what was recorded.
    let cannotOpen: (URL) throws -> TimeInterval = { _ in throw Unreadable() }
    let tooShort: (URL) throws -> TimeInterval = { _ in seconds(200) - 1 }
    for broken in [cannotOpen, tooShort] {
        let found = folder.prepared(broken)
        #expect(found.map(\.file) == [file] && found[0].playable == nil)
        guard case .keep(.saveFailed) = RecordingRecovery.plan(found, live: [], home: { _ in .notebook(home) })[0].decision else {
            Issue.record("must stay in the list"); continue
        }
        #expect(try folder.names() == [file.name])
        #expect(try Data(contentsOf: folder.url.appending(path: file.name)) == before)
    }
    // The copy can't be written (the same path as a full disk).
    let part = folder.url.appending(path: finished(file).name + ".part", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: part, withIntermediateDirectories: false)
    #expect(folder.prepared().map(\.file) == [file])
    #expect(try Data(contentsOf: folder.url.appending(path: file.name)) == before)
    try? FileManager.default.removeItem(at: part)

    #expect(folder.prepared().map(\.file) == [finished(file)])
}

@Test func aCrashWhileFinishingIsPickedUpAtTheNextLaunch() throws {
    let folder = try Folder()
    let frames = payloads(120), file = try folder.leave(frames: frames)
    let original = try Data(contentsOf: folder.url.appending(path: file.name))
    let whole = folder.url.appending(path: finished(file).name)
    _ = folder.prepared()
    let copy = try Data(contentsOf: whole)

    // Died while copying; after the copy but before the .aac was removed; with a copy that was never checked.
    let left: [(name: String, bytes: Data)] = [
        (whole.lastPathComponent + ".part", copy.prefix(900)), (whole.lastPathComponent, copy), (whole.lastPathComponent, copy.prefix(40)),
    ]
    for (name, bytes) in left {
        try? FileManager.default.removeItem(at: whole)
        try original.write(to: folder.url.appending(path: file.name))
        try bytes.write(to: folder.url.appending(path: name))
        let found = folder.prepared()
        #expect(found.map(\.file) == [finished(file)], "one recording, not two")
        #expect(found.first?.playable != nil)
        #expect(try Data(contentsOf: whole) == copy)
        #expect(try folder.names() == [whole.lastPathComponent])
    }
}

@Test func filesWithoutAudioAndLiveFilesAreNotTouched() throws {
    let folder = try Folder()
    let running = try folder.leave(frames: payloads(5)), empty = try folder.leave(frames: [], cut: 5)
    let other = RecordingFile(notebookID: UUID(), stage: .running)
    try Data("not audio at all".utf8).write(to: folder.url.appending(path: other.name))
    let names = try folder.names()
    let plan = RecordingRecovery.plan(folder.prepared(live: [running.name]), live: [running.name], home: { .notebook($0) })
    #expect(plan.count == 3)
    for (found, decision) in plan { #expect(decision == (found.file == running ? .skipLive : .keep(.damaged))) }
    #expect(plan.contains { $0.found.file == empty })
    #expect(try folder.names() == names)
}

/// Stopping within a second may delete the file, but only when it holds nothing worth keeping.
@Test func onlyAMistakenTapIsTooShortToKeep() throws {
    let folder = try Folder()
    func tooShort(_ frames: Int, cut: Int = 0) throws -> Bool {
        RecordingRecovery.isTooShort(folder.url.appending(path: try folder.leave(frames: payloads(frames), cut: cut).name))
    }
    #expect(try tooShort(0) && tooShort(0, cut: 5) && tooShort(21), "21 frames are 0.49 s")
    #expect(try !tooShort(22) && !tooShort(40))
    #expect(RecordingRecovery.isTooShort(folder.url.appending(path: "never made.aac")))
    #expect(!RecordingRecovery.isTooShort(folder.url), "something that can't be read isn't thrown away")
}

@Test func anUnfinishedFileNeverGoesIntoANotebook() {
    let found = RecordingRecovery.Found(file: RecordingFile(notebookID: UUID(), stage: .running), byteCount: 9, created: nil, duration: 60)
    #expect(RecordingRecovery.plan([found], live: [], home: { .notebook($0) }).map(\.decision) == [.keep(.damaged)])
}

@Test @MainActor func aRecordingCutOffByACrashReturnsToItsNotebook() throws {
    let folder = try Folder()
    let store = try freshStore(folder.url.appending(path: "Library", directoryHint: .isDirectory))
    let notebook = try store.createNotebook(title: "Lecture", coverColor: .black).id
    let frames = payloads(500), file = try folder.leave(notebook, frames: frames, cut: 100)
    let sweep = store.recoverRecordings(folder.prepared(), live: [])
    #expect(sweep.kept.isEmpty && sweep.attached.map(\.recording.id) == [file.recordingID])
    let saved = try #require(try store.recordings(in: notebook).first)
    #expect(abs(saved.duration - seconds(500)) < 0.001)
    let asset = LibraryStore.assetsURL(rootURL: store.rootURL, notebookID: notebook).appending(path: saved.assetID)
    #expect(try M4A(asset).frames() == frames)
    #expect(RecordingRecovery.found(in: folder.url).isEmpty, "nothing left behind")
}

#if canImport(AVFoundation)
// NEEDS A MAC: real AAC from Apple's encoder and Apple's reader. It doesn't exist in the Linux run, where the tests
// above check the same steps with made-up frames. A microphone can't be used here: whether AVAudioRecorder writes as
// steadily as AVAudioFile needs a real recording killed on a device.
@Test func onAMacARecordingThatWasNeverClosedPlaysAfterRecovery() throws {
    let folder = try Folder()
    let rate = 44_100.0, length = 60
    let file = RecordingFile(notebookID: UUID(), at: start, stage: .running), url = folder.url.appending(path: file.name)
    let writer = try AVAudioFile(forWriting: folder.url.appending(path: "writing.aac"),
                                 settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1],
                                 commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: AVAudioFrameCount(rate)))
    buffer.frameLength = buffer.frameCapacity
    let samples = try #require(buffer.floatChannelData)[0]
    let step = 2 * Double.pi * 440 / rate   // a 440 Hz tone
    for i in 0..<Int(rate) { samples[i] = Float(0.5 * sin(Double(i) * step)) }
    for _ in 0..<length { try writer.write(from: buffer) }
    // The bytes on disk now, with the writer still open, are what a kill leaves. Cut into the last frame as well.
    try Data(contentsOf: folder.url.appending(path: "writing.aac")).dropLast(3).write(to: url)

    let ready = folder.prepared { url in   // the same as AudioCapture.duration(of:)
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.fileFormat.sampleRate
    }
    let found = try #require(ready.first)
    writer.close()
    #expect(found.file == finished(file))
    let duration = try #require(found.playable, "Apple's reader opens it")
    #expect(duration > Double(length) - 5 && duration < Double(length) + 0.5, "at most a few seconds lost: \(duration)")
    // The player opens it as the app does, by a hint: assets have no extension.
    let asset = folder.url.appending(path: "asset")
    try FileManager.default.copyItem(at: found.url, to: asset)
    let player = try AVAudioPlayer(contentsOf: asset, fileTypeHint: AVFileType.m4a.rawValue)
    #expect(abs(player.duration - duration) < 0.1)
    // It decodes to the end, and it is still the tone.
    let reader = try AVAudioFile(forReading: found.url)
    reader.framePosition = max(0, reader.length - Int64(rate))
    let tail = try #require(AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: AVAudioFrameCount(rate)))
    try reader.read(into: tail)
    let out = try #require(tail.floatChannelData)[0]
    let loudest = (0..<Int(tail.frameLength)).map { abs(out[$0]) }.max() ?? 0
    #expect(tail.frameLength > 40_000 && loudest > 0.3)
}
#endif
